source "$(dirname "$0")/lib.sh"

T=_out/tmp/test_check_vhd
rm -rf "$T"
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

# raw_disk FILE SIZE NAME: a GPT disk with one partition called NAME.
raw_disk() {
  truncate -s "$2" "$1"
  printf 'label: gpt\nsize=8MiB, name=%s\n' "$3" | sfdisk --quiet "$1" >/dev/null
}

# vhd RAW OUT SUBFORMAT
vhd() {
  qemu-img convert -f raw -O vpc -o "subformat=$3,force_size=on" "$1" "$2"
}

raw_disk "$T/good.raw" 64MiB IMAGECACHE
raw_disk "$T/other.raw" 64MiB OTHER
raw_disk "$T/unaligned.raw" $((64 * 1024 * 1024 + 512 * 1024)) IMAGECACHE
vhd "$T/good.raw" "$T/good.vhd" fixed
vhd "$T/other.raw" "$T/nocache.vhd" fixed
vhd "$T/good.raw" "$T/dynamic.vhd" dynamic
vhd "$T/unaligned.raw" "$T/unaligned.vhd" fixed

out=$(scripts/check-vhd.sh "$T/good.vhd") || fail "good VHD rejected"
assert_eq "8388608" "$out" "prints the IMAGECACHE partition size"

assert_fails "no IMAGECACHE" scripts/check-vhd.sh "$T/nocache.vhd"
assert_contains "$OUTPUT" "IMAGECACHE" "names the missing partition"
out=$(scripts/check-vhd.sh --plain "$T/nocache.vhd") || fail "plain VHD rejected"
assert_eq "0" "$out" "plain VHD has no IMAGECACHE"
assert_fails "cached VHD as plain" scripts/check-vhd.sh --plain "$T/good.vhd"
assert_fails "invalid disk as plain" scripts/check-vhd.sh --plain "$T/dynamic.vhd"
assert_fails "dynamic VHD" scripts/check-vhd.sh "$T/dynamic.vhd"
assert_contains "$OUTPUT" "fixed" "names the format problem"
assert_fails "unaligned" scripts/check-vhd.sh "$T/unaligned.vhd"
assert_contains "$OUTPUT" "1 MiB" "names the alignment problem"
assert_eq "1" "$(wc -l <<<"$OUTPUT")" "one line per failed property"
assert_fails "missing file" scripts/check-vhd.sh "$T/nope.vhd"
assert_contains "$OUTPUT" "$T/nope.vhd" "names the missing file"
assert_eq "1" "$(wc -l <<<"$OUTPUT")" "missing file is one line"
