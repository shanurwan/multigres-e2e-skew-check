#!/usr/bin/env bash
# Files one validation under validations/<commit>/ and adds it to validations/README.md.
#   validate/publish.sh <commit> <previous commit> <artifact dir> <run url>
set -euo pipefail
sha=$1 prev=$2 out=$3 url=$4
dir=validations/$sha
mkdir -p "$dir"
cp "$out/result.json" "$dir/result.json"
for f in verify.json timeline.txt verify-release.txt images-before.txt images-after.txt; do
  [ -f "$out/$f" ] && cp "$out/$f" "$dir/$f"
done
passed=$(jq -r .passed "$out/result.json")
echo "$sha" > validations/last-seen.txt
if [ "$passed" = true ]; then
  # The next build is upgraded from this one, so keep its installer.
  cp "$out/install.yaml" "$dir/install.yaml"
  echo "$sha" > validations/last-passed.txt
fi

verdict=$([ "$passed" = true ] && echo "**pass**" || echo "**FAIL**")
date=$(date -u +%Y-%m-%d)
{
  echo "# Validation of $sha"
  echo
  echo "$verdict on $date, upgrading from \`${prev:0:8}\`. [Workflow run]($url)."
  echo
  echo "| Check | Result | Detail |"
  echo "|---|---|---|"
  jq -r '.checks[] | "| \(.name) | \(.result) | \(.note | gsub("\\|"; "/")) |"' "$out/result.json"
} > "$dir/README.md"

rel=out-release
if [ -f "$rel/result.json" ]; then
  mkdir -p "$dir/from-v0.11.1"
  for f in result.json verify.json timeline.txt upgrade.txt; do [ -f "$rel/$f" ] && cp "$rel/$f" "$dir/from-v0.11.1/$f"; done
  {
    echo
    echo "## Upgrading from v0.11.1, the latest stable release"
    echo
    echo "| Check | Result | Detail |"
    echo "|---|---|---|"
    jq -r '.checks[] | "| \(.name) | \(.result) | \(.note | gsub("\\|"; "/")) |"' "$rel/result.json"
  } >> "$dir/README.md"
fi

row="| $date | [\`${sha:0:8}\`]($sha/README.md) | \`${prev:0:8}\` | $verdict | $(jq -r '[.checks[] | select(.name=="acked-writes") | .note][0] // "–"' "$out/result.json") |"
awk -v row="$row" '{print} /^\|---/ && !done {print row; done=1}' validations/README.md > validations/README.md.new
mv validations/README.md.new validations/README.md
