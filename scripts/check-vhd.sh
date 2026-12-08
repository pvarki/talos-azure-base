#!/usr/bin/env bash
# Usage: scripts/check-vhd.sh FILE
# Verifies FILE is a VHD that Azure accepts and that carries the image cache:
# a fixed VHD (512-byte `conectix` footer with disk type 2), a virtual size
# (file size minus the footer) that is a multiple of 1 MiB, and a GPT
# partition named IMAGECACHE. On success prints the IMAGECACHE partition size
# in bytes and exits 0; otherwise prints one line per failed property to
# stderr and exits 1.
set -euo pipefail

(($# == 1)) || { echo "usage: $0 FILE" >&2; exit 2; }
file=$1

if [[ ! -f "$file" || ! -r "$file" ]]; then
  echo "cannot read VHD [$file]" >&2
  exit 1
fi

size=$(stat -c %s "$file")
errors=()

# The footer as one hex string: cookie at byte 0, disk type at bytes 60-63.
footer=
((size >= 512)) && footer=$(tail -c 512 "$file" | od -A n -t x1 -v | tr -d ' \n')
if [[ "${footer:0:16}" != "636f6e6563746978" || "${footer:120:8}" != "00000002" ]]; then
  errors+=("$file is not a fixed VHD (no conectix footer with disk type 2)")
fi

if ((size < 512 || (size - 512) % 1048576 != 0)); then
  errors+=("$file virtual size $((size - 512)) bytes is not a multiple of 1 MiB")
fi

# sfdisk warns about the backup GPT header not being at the end (the footer
# follows it); those warnings are expected and dropped.
cache=$(sfdisk --json "$file" 2>/dev/null |
  jq -r 'first(.partitiontable as $t | $t.partitions[]?
          | select(.name == "IMAGECACHE") | .size * $t.sectorsize) // empty' \
  2>/dev/null) || cache=
if [[ -z "$cache" ]]; then
  errors+=("$file has no GPT partition named IMAGECACHE")
fi

if ((${#errors[@]})); then
  printf '%s\n' "${errors[@]}" >&2
  exit 1
fi
echo "$cache"
