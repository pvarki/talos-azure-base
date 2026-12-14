#!/usr/bin/env bash
# Usage: nix run .#lock [-- [--refresh] [--jobs N]]
# Brings nix/lock.json in step with versions.json, images.nix, extensions.nix
# and nix/addons.nix: the hash of every download the build makes, the digest
# each image tag stands for, and the build of each extension made for the
# Talos version. Run it from the repository root after changing any of those
# files, and commit the result.
#
# Entries that are still wanted are kept as they are, so a tag that has moved
# upstream keeps its recorded digest. --refresh looks every entry up again.
# Entries that are no longer wanted are dropped. talosctl writes the image
# downloads, so a new Talos version downloads every image again, at the
# digest already recorded. An extension is looked up again for a new Talos
# version, in the list of extension builds Sidero Labs publishes with it.
#
# Images are downloaded N at a time (--jobs N, default 8). Each one is
# recorded in the lock as soon as it is done, so a run that is interrupted or
# fails on one image carries on from there the next time. Every download in
# progress is staged under _out/tmp, so more jobs need more free disk.
#
# Everything downloaded here is added to the Nix store, so the build that
# follows does not download it again, and linked from _out/downloads, so
# `nix store gc` keeps it. Images are pulled with your own Docker
# credentials (~/.docker/config.json, or $DOCKER_CONFIG).
#
# LOCK_SPEC, FETCH_IMAGE, FETCH_ROOTFS and FETCH_EXTENSION are set by the Nix
# wrapper.
set -euo pipefail

usage() {
  echo "usage: nix run .#lock [-- [--refresh] [--jobs N]]" >&2
  exit 2
}
refresh=
jobs=8
while (($#)); do
  case $1 in
    --refresh) refresh=1; shift ;;
    --jobs)
      [[ ${2:-} =~ ^[1-9][0-9]*$ ]] || usage
      jobs=$2
      shift 2
      ;;
    *) usage ;;
  esac
done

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
# The image downloads run in a session of their own (see below), so that
# leaving, Ctrl-C included, stops all of them: talosctl does not stop on one
# interrupt, and nothing may still write to the files deleted here.
downloads=
cleanup() {
  if [[ -n $downloads ]] && kill -TERM -- "-$downloads" 2>/dev/null; then
    for _ in {1..10}; do
      kill -0 -- "-$downloads" 2>/dev/null || break
      sleep 0.2
    done
    kill -KILL -- "-$downloads" 2>/dev/null || true
    for _ in {1..10}; do
      kill -0 -- "-$downloads" 2>/dev/null || break
      sleep 0.2
    done
  fi
  chmod -R u+w "$work" 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/tmp"

# edit JQ_ARGS...: rewrite the lock with a jq program, keys sorted. The new
# file replaces the old one in one step, so an interrupt cannot truncate it.
# The image downloads run side by side and each records its own entry, so
# only one edit runs at a time.
edit() {
  (
    flock 9
    jq -S "$@" "$lock" >"$work/lock.json"
    mv "$work/lock.json" "$lock"
  ) 9>"$work/edit.lock"
}

# add_to_store NAME DIR: print DIR's hash and add it to the Nix store under
# NAME, where the build's fixed-output derivation of that name will find it.
add_to_store() {
  nix hash path "$2"
  nix store add --name "$1" "$2" >/dev/null
}

# drv_name STRING: the derivation name nix/image.nix makes of STRING with
# lib.strings.sanitizeDerivationName.
drv_name() {
  local name
  name=$(sed -E 's/[^[:alnum:]+._?=-]+/-/g' <<<"$1")
  ((${#name} <= 207)) || name=${name: -207}
  echo "$name"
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

echo "==> extensions" >&2
talos=$(jq -r .talos "$LOCK_SPEC")
index=$(jq -r .extensions.index "$LOCK_SPEC")
digests=
for name in $(jq -r '.extensions.names[]' "$LOCK_SPEC"); do
  have=$(jq -r --arg n "$name" '.extensions[$n].talos // ""' $lock)
  [[ -n $refresh || $have != "$talos" ]] || continue
  # The index names every extension built for this Talos version, one
  # REGISTRY/NAME:TAG@DIGEST per line. It is read once, and only when needed.
  if [[ -z $digests ]]; then
    digests=$(crane export --platform linux/amd64 "$index" - | tar -xO image-digests) ||
      { echo "lock: could not read image-digests from $index" >&2; exit 1; }
  fi
  ref=$(jq -Rrn --arg n "$name" \
    'first(inputs | select(sub("^[^/]*/"; "") | startswith($n + ":"))) // empty' <<<"$digests")
  if [[ $ref != *@sha256:* ]]; then
    echo "lock: there is no extension $name for Talos $talos (see image-digests in $index)" >&2
    exit 1
  fi
  image=${ref%@*}
  echo "    $name $image" >&2
  bash "$FETCH_EXTENSION" "$ref" "$work/extension"
  hash=$(add_to_store "$(drv_name "extension-$image")" "$work/extension")
  rm -rf "$work/extension"
  edit --arg n "$name" --arg i "$image" --arg d "${ref##*@}" --arg h "$hash" --arg t "$talos" \
    '.extensions[$n] = {image: $i, digest: $d, hash: $h, talos: $t}'
done
edit --slurpfile spec "$LOCK_SPEC" \
  '.extensions = (.extensions // {} | with_entries(select(.key | IN($spec[0].extensions.names[]))))'

echo "==> image lists" >&2
talosctl=$(nix build .#talosctl --no-link --print-out-paths)
lists=$(nix build .#image-lists --no-link --print-out-paths)
edit --rawfile system "$lists/system.txt" --rawfile addons "$lists/addons.txt" \
  '.lists = {system: ($system | split("\n") | map(select(. != ""))),
             addons: ($addons | split("\n") | map(select(. != "")))}'

# Every image the real build and the test build need.
wanted=$(jq -r --slurpfile spec "$LOCK_SPEC" \
  '$spec[0].images + .lists.system + .lists.addons | unique | .[]' $lock)

# lock_image REF: download REF, add it to the Nix store and record it in the
# lock. xargs runs one bash per image for this, so the function and all it
# uses are exported below.
lock_image() {
  local ref=$1 job digest pull name hash
  job=$(mktemp -d "$work/image.XXXXXX")
  mkdir "$job/tmp"
  if [[ $ref == *@sha256:* ]]; then
    digest=${ref##*@}
    pull=$ref
  else
    # A new Talos version downloads the digest already locked; only a new
    # entry or --refresh asks the registry what the tag stands for.
    digest=$(jq -r --arg r "$ref" '.images[$r].digest // ""' "$lock")
    if [[ -n $refresh || -z $digest ]]; then
      digest=$(crane digest "$ref") || { echo "lock: no digest for $ref" >&2; return 1; }
    fi
    pull=$ref@$digest
  fi
  echo "    $ref" >&2
  # The output of downloads running side by side would be unreadable, so it
  # is only shown for one that fails.
  if ! TMPDIR=$job/tmp PATH=$talosctl/bin:$PATH \
    bash "$FETCH_IMAGE" "$pull" "$job/image" >"$job/log" 2>&1; then
    {
      echo "lock: could not download $ref:"
      sed 's/^/    /' "$job/log"
    } >&2
    return 1
  fi
  # The same name nix/image.nix gives the image's derivation.
  name=$(drv_name "image-$ref-talos-$talos")
  hash=$(add_to_store "$name" "$job/image")
  edit --arg r "$ref" --arg d "$digest" --arg h "$hash" --arg t "$talos" \
    '.images[$r] = {digest: $d, hash: $h, talos: $t}'
  chmod -R u+w "$job"
  rm -rf "$job"
}

echo "==> images" >&2
todo=()
while IFS= read -r ref; do
  have=$(jq -r --arg r "$ref" '.images[$r].talos // ""' $lock)
  [[ -n $refresh || $have != "$talos" ]] || continue
  todo+=("$ref")
done <<<"$wanted"

# An image that fails does not stop the others: xargs runs them all and
# reports at the end whether any failed. setsid puts xargs and the downloads
# in a session of their own, which `cleanup` stops as one.
export -f lock_image edit add_to_store drv_name
export work lock refresh talos talosctl
if ((${#todo[@]})); then
  printf '%s\0' "${todo[@]}" >"$work/todo"
  setsid xargs -0 -n 1 -P "$jobs" -a "$work/todo" \
    bash -euo pipefail -c 'lock_image "$1"' lock_image &
  downloads=$!
  if ! wait "$downloads"; then
    echo "lock: not every image could be locked. The others are recorded in $lock:" \
      "fix the cause and run this again." >&2
    exit 1
  fi
  downloads=
fi

edit --arg wanted "$wanted" \
  '($wanted | split("\n")) as $w | .images |= with_entries(select(.key as $k | $w | index($k)))'

# A garbage-collection root for everything the builds download.
nix build .#downloads --out-link _out/downloads
echo "$lock: $(jq -r '"\(.images | length) images, \(.extensions | length) extensions"' $lock)" >&2
