#!/usr/bin/env bash
# Usage: scripts/check-image-cache.sh VHD CACHE...
# Verifies that the IMAGECACHE partition of VHD holds exactly the files of
# the given image caches (directories in the Talos "flat" layout, as
# nix/fetch-image.sh writes them): every file present with the same content,
# and no file besides. Prints the number of files and exits 0; otherwise
# prints what differs to stderr and exits 1.
#
# Reads the partition with debugfs, so it needs no root and no mount. Needs
# TMPDIR to have room for a copy of the partition.
set -euo pipefail

(($# >= 2)) || { echo "usage: $0 VHD CACHE..." >&2; exit 2; }
vhd=$1
shift

table=$(sfdisk --json "$vhd" 2>/dev/null) || table=
read -r start size < <(jq -r '.partitiontable.partitions[]?
  | select(.name == "IMAGECACHE") | "\(.start) \(.size)"' <<<"$table") || true
[[ -n "${start:-}" ]] || { echo "$vhd has no GPT partition named IMAGECACHE" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dd if="$vhd" of="$work/cache.img" bs=512 skip="$start" count="$size" conv=sparse status=none

# The files in the partition, as paths relative to its root.
in_partition() {
  local dir=$1 kind name
  # `ls -p` prints /inode/mode/uid/gid/name/size/; mode 04xxxx is a directory.
  while IFS=/ read -r _ _ kind _ _ name _; do
    case $name in . | .. | lost+found | "") continue ;; esac
    if [[ $kind == 04* ]]; then
      in_partition "$dir/$name"
    else
      echo "${dir#/}/$name"
    fi
  done < <(debugfs -R "ls -p $dir" "$work/cache.img" 2>/dev/null)
}

wanted=$(for cache in "$@"; do (cd "$cache" && find . -type f -printf '%P\n'); done | sort -u)
found=$(in_partition "" | sed 's|^/||' | sort)
if [[ "$wanted" != "$found" ]]; then
  echo "the IMAGECACHE partition of $vhd does not hold the expected files:" >&2
  diff <(echo "$wanted") <(echo "$found") | sed -n 's/^< /  missing: /p; s/^> /  unexpected: /p' >&2
  exit 1
fi

bad=0
for cache in "$@"; do
  while IFS= read -r file; do
    if ! debugfs -R "cat /$file" "$work/cache.img" 2>/dev/null | cmp -s - "$cache/$file"; then
      echo "$file in the IMAGECACHE partition of $vhd differs from $cache/$file" >&2
      bad=1
    fi
  done < <(cd "$cache" && find . -type f -printf '%P\n')
done
((bad == 0)) || exit 1
wc -l <<<"$wanted"
