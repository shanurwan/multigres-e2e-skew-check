#!/usr/bin/env bash
# Checks one operator build the way an operator of a running cluster meets it:
# install the previous build, create a 3-cell cluster, start writing, upgrade the
# operator to the new build with server-side apply, then a planned switchover and
# a primary pod kill, and finally re-read every acknowledged write.
#
#   validate/run.sh <previous install.yaml> <new install.yaml> <out dir> <ackcheck binary>
#
# Needs a kind cluster made from validate/kind-config.yaml, and kubectl and jq.
# Writes <out>/result.json, timeline.txt and the raw evidence next to them.
set -uo pipefail
prev=$1 new=$2 out=$3 ack=$4
here=$(cd "$(dirname "$0")" && pwd)
ns=multigres-demo
opns=multigres-operator
mkdir -p "$out"
t0=$(date +%s)
log() { printf '%s +%ss %s\n' "$(date -u +%H:%M:%S)" $(( $(date +%s) - t0 )) "$*" | tee -a "$out/timeline.txt"; }
checks=()
check() {  # name, pass|fail|skip, note
  checks+=("$(jq -nc --arg n "$1" --arg r "$2" --arg d "$3" '{name:$n,result:$r,note:$d}')")
  log "check $1: $2 ($3)"
}
phase() { kubectl -n $ns get multigrescluster demo -o jsonpath='{.status.phase}' 2>/dev/null; }
wait_phase() {  # seconds; echoes how long it took, or fails
  local limit=$1 s=$(date +%s)
  while [ $(( $(date +%s) - s )) -lt "$limit" ]; do
    [ "$(phase)" = Healthy ] && { echo $(( $(date +%s) - s )); return 0; }
    sleep 3
  done
  return 1
}
operator_ready() {
  local d
  for d in $(kubectl -n $opns get deploy -o name); do
    kubectl -n $opns rollout status "$d" --timeout=5m >/dev/null || return 1
  done
}
images() { kubectl -n $ns get pods -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' | sort -u; }
primary() {  # the pool pod whose Postgres is not in recovery
  local p r
  for p in $(kubectl -n $ns get pods --no-headers -o custom-columns=N:.metadata.name | grep pool-default); do
    r=$(timeout 10 kubectl -n $ns exec "$p" -c postgres -- sh -c \
      'PGPASSWORD="$(cat /etc/postgres-password/* | head -1)" psql -h /var/lib/pooler/pg_sockets -U postgres -d postgres -Atc "select pg_is_in_recovery()"' 2>/dev/null)
    [ "$r" = f ] && { echo "$p"; return 0; }
  done
  return 1
}
wait_new_primary() {  # old pod name, seconds
  local s=$(date +%s) p
  while [ $(( $(date +%s) - s )) -lt "$2" ]; do
    p=$(primary) && [ "$p" != "$1" ] && { echo "$p"; return 0; }
    sleep 2
  done
  return 1
}
finish() {
  printf '%s\n' "${checks[@]}" | jq -s --arg prev "$prev" --arg new "$new" \
    '{checks: ., passed: (map(select(.result=="fail"))|length==0)}' > "$out/result.json"
  kubectl -n $ns get multigrescluster demo -o yaml > "$out/cluster-final.yaml" 2>/dev/null
  kubectl -n $ns get pods -o wide > "$out/pods-final.txt" 2>/dev/null
  kubectl -n $opns logs deploy/"$(kubectl -n $opns get deploy -o name | head -1 | cut -d/ -f2)" --tail=400 > "$out/operator.log" 2>/dev/null
  log "done: $(jq -r 'if .passed then "PASS" else "FAIL" end' "$out/result.json")"
  jq -e .passed "$out/result.json" >/dev/null
}

# 1. The previous build, and a cluster on it.
log "install previous build"
if kubectl apply --server-side -f "$prev" > "$out/install-previous.txt" 2>&1 && operator_ready; then
  check install-previous pass "operator ready"
else
  check install-previous fail "see install-previous.txt"; finish; exit 1
fi
kubectl create ns $ns >/dev/null 2>&1
kubectl -n $ns create secret generic multigres-admin-password --from-literal=password="$(head -c 18 /dev/urandom | od -An -tx1 | tr -d ' \n')" >/dev/null
# The operator generates its webhook certificates after its pod is Ready, so the
# first creates can be refused for a short while. Retry for up to 3 minutes.
applied=false
for _ in $(seq 36); do
  if kubectl apply --server-side -f "$here/cluster.yaml" > "$out/cluster-apply.txt" 2>&1; then applied=true; break; fi
  sleep 5
done
if [ "$applied" != true ]; then
  check cluster-healthy fail "cluster create refused for 3 min: $(tail -1 "$out/cluster-apply.txt" | cut -c1-200)"; finish; exit 1
fi
if took=$(wait_phase 900); then
  check cluster-healthy pass "Healthy ${took}s after create"
else
  check cluster-healthy fail "not Healthy after 900s (phase $(phase))"; finish; exit 1
fi
images > "$out/images-before.txt"

# 2. The writer: one pod, 4 connections through the gateway, every attempt logged.
kubectl -n $ns run ackcheck --image=alpine:3.20 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"ackcheck","image":"alpine:3.20","command":["sleep","86400"],"env":[{"name":"PGPASSWORD","valueFrom":{"secretKeyRef":{"name":"multigres-admin-password","key":"password"}}},{"name":"DATABASE_URL","value":"postgres://postgres:$(PGPASSWORD)@demo-multigateway:5432/postgres?sslmode=disable"}]}]}}' >/dev/null
kubectl -n $ns wait pod/ackcheck --for=condition=Ready --timeout=3m >/dev/null
kubectl -n $ns cp "$ack" ackcheck:/ackcheck && kubectl -n $ns exec ackcheck -- chmod +x /ackcheck
kubectl -n $ns exec ackcheck -- sh -c '/ackcheck run -run lanea -workers 4 -rate 25 -timeout 2s -duration 60m -out /tmp/lanea > /tmp/lanea.log 2>&1 & echo $! > /tmp/ack.pid'
log "writer started"
sleep 45

# 3. Upgrade the operator under load.
log "upgrade operator to the new build"
s=$(date +%s)
applied=false
if kubectl apply --server-side -f "$new" > "$out/upgrade.txt" 2>&1; then
  applied=true
elif grep -q "rollingUpdate: Forbidden" "$out/upgrade.txt"; then
  # multigres/multigres-operator#850: an install that predates the Recreate strategy
  # keeps the server-defaulted rollingUpdate under server-side apply. Record it, then
  # try the one-time patch the issue describes and apply again.
  check upgrade-apply known "#850: $(grep -m1 'rollingUpdate: Forbidden' "$out/upgrade.txt" | cut -c1-160)"
  kubectl -n $opns patch deploy multigres-operator-controller-manager --type=merge \
    -p '{"spec":{"strategy":{"type":"Recreate","rollingUpdate":null}}}' >> "$out/upgrade.txt" 2>&1
  if kubectl apply --server-side -f "$new" >> "$out/upgrade.txt" 2>&1; then
    applied=true
    log "applied after the #850 patch"
  fi
fi
if [ "$applied" = true ]; then
  want=$(grep -m1 -oE 'ghcr.io/multigres/multigres-operator[@:][^"[:space:]]+' "$new")
  live=$(kubectl -n $opns get deploy multigres-operator-controller-manager -o jsonpath='{.spec.template.spec.containers[0].image}')
  if operator_ready && [ "$live" = "$want" ]; then
    check upgrade-rollout pass "operator on the new build $(( $(date +%s) - s ))s after the apply"
  elif [ "$live" != "$want" ]; then
    check upgrade-rollout fail "operator still runs $live"
  else
    check upgrade-rollout fail "operator did not become ready"
  fi
else
  check upgrade-apply fail "kubectl apply failed: $(grep -m1 -iE 'error|conflict|invalid' "$out/upgrade.txt" | cut -c1-200)"
fi
sleep 30   # give the operator time to start any data-plane rollout
if took=$(wait_phase 900); then
  check cluster-after-upgrade pass "Healthy ${took}s after the operator rolled"
else
  check cluster-after-upgrade fail "not Healthy 900s after the upgrade (phase $(phase))"
fi
images > "$out/images-after.txt"
changed=$(comm -13 "$out/images-before.txt" "$out/images-after.txt" | wc -l)
log "data-plane images changed: $changed"

# 4. A planned switchover.
old=$(primary)
log "switchover from $old"
echo 0-inf | kubectl -n $ns exec -i deploy/demo-multiadmin -- /multigres/bin/multigres cluster switch-primary \
  --admin-server localhost:18070 --reason "lane A" > "$out/switchover.txt" 2>&1
if p=$(wait_new_primary "$old" 120); then
  check switchover pass "primary moved to $p"
else
  check switchover fail "primary still $old after 120s (see switchover.txt)"
fi
wait_phase 300 >/dev/null
sleep 20

# 5. An unplanned primary loss.
old=$(primary)
log "kill primary $old"
kubectl -n $ns delete pod "$old" --grace-period=0 --force --wait=false > /dev/null 2>&1
if p=$(wait_new_primary "$old" 180); then
  check primary-kill pass "new primary $p"
else
  check primary-kill fail "no new primary within 180s"
fi
if took=$(wait_phase 600); then
  check cluster-after-kill pass "Healthy ${took}s after the new primary"
else
  check cluster-after-kill fail "not Healthy 600s after the kill (phase $(phase))"
fi
sleep 30

# 6. Stop the writer and re-read every acknowledged write.
kubectl -n $ns exec ackcheck -- sh -c 'kill -TERM "$(cat /tmp/ack.pid)"; while kill -0 "$(cat /tmp/ack.pid)" 2>/dev/null; do sleep 1; done'
kubectl -n $ns exec ackcheck -- /ackcheck verify -run lanea -out /tmp/lanea > "$out/verify.json" 2> "$out/verify.err"
if jq -e '.acked > 0' "$out/verify.json" >/dev/null 2>&1; then
  v=$(jq -r '"\(.lost_acked) of \(.acked) acknowledged writes lost, longest gap \([.outages[]?.seconds] | max // 0) s, \(.ambiguous) ambiguous (\(.ambiguous_present) committed)"' "$out/verify.json")
  if jq -e '.lost_acked == 0' "$out/verify.json" >/dev/null; then check acked-writes pass "$v"; else check acked-writes fail "$v"; fi
else
  check acked-writes fail "verify produced no result (see verify.err)"
fi

finish
