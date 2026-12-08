#!/usr/bin/env bash
# Usage: nix run .#lock [-- --refresh]
# Brings nix/lock.json in step with versions.json, images.nix and
# nix/addons.nix: the hash of every download the build makes, and the digest
# each image tag stands for. Run it from the repository root after changing
# any of those files, and commit the result.
#
# Entries that are still wanted are kept as they are, so a tag that has moved
# upstream keeps its recorded digest. --refresh looks every entry up again.
# Entries that are no longer wanted are dropped. talosctl writes the image
# downloads, so a new Talos version downloads every image again, at the
# digest already recorded.
#
# Everything downloaded here is added to the Nix store, so the build that
# follows does not download it again, and linked from _out/downloads, so
# `nix store gc` keeps it. Images are pulled with your own Docker
# credentials (~/.docker/config.json, or $DOCKER_CONFIG).
#
# LOCK_SPEC, FETCH_IMAGE and FETCH_ROOTFS are set by the Nix wrapper.
set -euo pipefail

refresh=
case "${1:-}" in
  --refresh) refresh=1 ;;
  "") ;;
  *) echo "usage: nix run .#lock [-- --refresh]" >&2; exit 2 ;;
esac

[[ -f flake.nix && -f versions.json && -d nix ]] ||
  { echo "run this from the repository root" >&2; exit 1; }

lock=nix/lock.json
[[ -f $lock ]] || echo '{"sources": {}, "lists": {"system": [], "addons": []}, "images": {}}' >$lock
# A flake in a git repository only sees files git knows about.
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git add --intent-to-add $lock
fi

# Downloads are staged on disk under _out/ (git-ignored), not in /tmp, which
# is often RAM.
mkdir -p _out/tmp
work=$(mktemp -d "$PWD/_out/tmp/lock.XXXXXX")
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
mkdir "$work/tmp"

# edit JQ_ARGS...: rewrite the lock with a jq program, keys sorted. The new
# file replaces the old one in one step, so an interrupt cannot truncate it.
edit() {
  jq -S "$@" $lock >"$work/lock.json"
  mv "$work/lock.json" $lock
}

# add_to_store NAME DIR: print DIR's hash and add it to the Nix store under
# NAME, where the build's fixed-output derivation of that name will find it.
add_to_store() {
  nix hash path "$2"
  nix store add --name "$1" "$2" >/dev/null
}

echo "==> sources" >&2
for name in $(jq -r '.sources | keys[]' "$LOCK_SPEC"); do
  version=$(jq -r --arg n "$name" '.sources[$n].version' "$LOCK_SPEC")
  url=$(jq -r --arg n "$name" '.sources[$n].url' "$LOCK_SPEC")
  have=$(jq -r --arg n "$name" '.sources[$n].version // ""' $lock)
  [[ -n $refresh || $have != "$version" ]] || continue
  echo "    $name $version" >&2
  args=(--json)
  [[ $(jq -r --arg n "$name" '.sources[$n].unpack // false' "$LOCK_SPEC") != true ]] || args+=(--unpack)
  hash=$(nix store prefetch-file "${args[@]}" "$url" | jq -r .hash)
  edit --arg n "$name" --arg v "$version" --arg h "$hash" '.sources[$n] = {version: $v, hash: $h}'
done

version=$(jq -r .imager.version "$LOCK_SPEC")
image=$(jq -r .imager.image "$LOCK_SPEC")
if [[ -n $refresh || $(jq -r '.sources.imager.version // ""' $lock) != "$version" ]]; then
  echo "    imager $version" >&2
  digest=$(crane digest "$image:$version")
  bash "$FETCH_ROOTFS" "$image@$digest" "$work/rootfs"
  hash=$(add_to_store "talos-imager-rootfs-$version" "$work/rootfs")
  chmod -R u+w "$work/rootfs"
  rm -rf "$work/rootfs"
  edit --arg v "$version" --arg d "$digest" --arg h "$hash" \
    '.sources.imager = {version: $v, digest: $d, hash: $h}'
fi

echo "==> image lists" >&2
talosctl=$(nix build .#talosctl --no-link --print-out-paths)
lists=$(nix build .#image-lists --no-link --print-out-paths)
edit --rawfile system "$lists/system.txt" --rawfile addons "$lists/addons.txt" \
  '.lists = {system: ($system | split("\n") | map(select(. != ""))),
             addons: ($addons | split("\n") | map(select(. != "")))}'

# Every image the real build and the test build need.
wanted=$(jq -r --slurpfile spec "$LOCK_SPEC" \
  '$spec[0].images + .lists.system + .lists.addons | unique | .[]' $lock)

echo "==> images" >&2
talos=$(jq -r .talos "$LOCK_SPEC")
while IFS= read -r ref; do
  have=$(jq -r --arg r "$ref" '.images[$r].talos // ""' $lock)
  [[ -n $refresh || $have != "$talos" ]] || continue
  echo "    $ref" >&2
  digest=$(jq -r --arg r "$ref" '.images[$r].digest // ""' $lock)
  if [[ $ref == *@sha256:* ]]; then
    digest=${ref##*@}
    pull=$ref
  else
    # A new Talos version downloads the digest already locked; only a new
    # entry or --refresh asks the registry what the tag stands for.
    [[ -z $refresh && -n $digest ]] || digest=$(crane digest "$ref")
    pull=$ref@$digest
  fi
  rm -rf "$work/image"
  TMPDIR=$work/tmp PATH=$talosctl/bin:$PATH bash "$FETCH_IMAGE" "$pull" "$work/image" >&2
  # The same name nix/image.nix gives the image's derivation.
  name=$(sed -E 's/[^[:alnum:]+._?=-]+/-/g' <<<"image-$ref-talos-$talos")
  ((${#name} <= 207)) || name=${name: -207}
  hash=$(add_to_store "$name" "$work/image")
  edit --arg r "$ref" --arg d "$digest" --arg h "$hash" --arg t "$talos" \
    '.images[$r] = {digest: $d, hash: $h, talos: $t}'
done <<<"$wanted"

edit --arg wanted "$wanted" \
  '($wanted | split("\n")) as $w | .images |= with_entries(select(.key as $k | $w | index($k)))'

# A garbage-collection root for everything the builds download.
nix build .#downloads --out-link _out/downloads
echo "$lock: $(jq '.images | length' $lock) images" >&2
