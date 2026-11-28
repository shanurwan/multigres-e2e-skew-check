#!/usr/bin/env bash
# Verifies a downloaded `current` release of the operator the way its RELEASE.md says,
# before anything is installed from it.
#
#   validate/verify-release.sh <download dir> <expected source commit>
#
# One change from RELEASE.md: `gh attestation verify` is run without --signer-workflow.
# gh rejects --signer-workflow together with --cert-identity, and --cert-identity is
# the stricter of the two (it pins the workflow file and the ref).
set -euo pipefail
dir=$1 sha=$2
repo=multigres/multigres-operator
ref=refs/heads/main
identity="https://github.com/$repo/.github/workflows/build-and-release.yaml@$ref"
issuer=https://token.actions.githubusercontent.com
cd "$dir"

echo "== checksums.txt signature"
cosign verify-blob --bundle checksums.txt.sigstore.json \
  --certificate-identity "$identity" --certificate-oidc-issuer "$issuer" checksums.txt
echo "== every file against checksums.txt"
sha256sum -c --ignore-missing checksums.txt

echo "== install.yaml is the expected commit"
grep -q "multigres-operator:$sha" install.yaml || { echo "install.yaml does not name $sha" >&2; exit 1; }

image=$(cat image.txt)
echo "== image $image is the one tagged with the commit"
digest=$(docker buildx imagetools inspect "ghcr.io/$repo:$sha" --format '{{json .Manifest}}' | jq -er .digest)
[ "$digest" = "${image##*@}" ] || { echo "ghcr.io/$repo:$sha is $digest, image.txt says ${image##*@}" >&2; exit 1; }

echo "== image signature"
cosign verify --certificate-identity "$identity" --certificate-oidc-issuer "$issuer" "$image" > /dev/null

echo "== build provenance"
gh attestation verify "oci://$image" --repo "$repo" --bundle-from-oci \
  --cert-identity "$identity" --signer-digest "$sha" \
  --source-ref "$ref" --source-digest "$sha" --deny-self-hosted-runners > /dev/null

echo "verified: $image from $sha"
