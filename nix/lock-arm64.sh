# The CI cache uses the same pinned indexes as amd64. Only system images
# and extensions need a second hash. Zarf supplies all workload images.
set -euo pipefail

lock=nix/lock.json
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
jq -er '
  (.lists[][] as $ref | ["images", $ref, $ref, .images[$ref]]),
  (.extensions | to_entries[] | ["extensions", .key, .value.image, .value])
  | @json' "$lock" > "$tmp/entries"
while IFS= read -r entry; do
  if jq -e '.[3].arm64Hash' <<< "$entry" >/dev/null; then continue; fi
  kind=$(jq -er '.[0]' <<< "$entry")
  ref=$(jq -er '.[2] | split("@")[0]' <<< "$entry")
  digest=$(jq -er '.[3].digest' <<< "$entry")
  echo "    linux/arm64 $ref" >&2
  fetch=$FETCH_IMAGE
  if [[ "$kind" == extensions ]]; then fetch=$FETCH_EXTENSION; fi
  bash "$fetch" "$ref@$digest" "$tmp/tree" arm64
  hash=$(nix hash path "$tmp/tree")
  jq -S --argjson e "$entry" --arg hash "$hash" '.[$e[0]][$e[1]].arm64Hash = $hash' "$lock" > "$tmp/lock"
  mv "$tmp/lock" "$lock"
  rm -rf "$tmp/tree"
done < "$tmp/entries"
