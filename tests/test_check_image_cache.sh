source "$(dirname "$0")/lib.sh"

T=_out/tmp/test_check_image_cache
rm -rf "$T"
mkdir -p "$T"
trap 'rm -rf "$T"' EXIT

# Two caches that share a blob, as two images that share a layer do.
mkdir -p "$T"/a/{blob,manifests/registry.example/app/reference} "$T"/b/{blob,manifests/registry.example/web/digest}
echo shared >"$T/a/blob/sha256-1"
echo shared >"$T/b/blob/sha256-1"
head -c 300000 /dev/urandom >"$T/a/blob/sha256-2"
echo manifest-a >"$T/a/manifests/registry.example/app/reference/1.0"
echo manifest-b >"$T/b/manifests/registry.example/web/digest/sha256-3"

# vhd_of DIR OUT: a fixed VHD whose IMAGECACHE partition is an ext4
# filesystem holding DIR.
vhd_of() {
  rm -f "$T/part.img" "$T/disk.raw"
  truncate -s 32MiB "$T/part.img"
  mke2fs -q -t ext4 -L IMAGECACHE -d "$1" "$T/part.img"
  truncate -s 64MiB "$T/disk.raw"
  printf 'label: gpt\nstart=2048, size=32MiB, name=IMAGECACHE\n' | sfdisk --quiet "$T/disk.raw" >/dev/null
  dd if="$T/part.img" of="$T/disk.raw" bs=512 seek=2048 conv=notrunc status=none
  qemu-img convert -f raw -O vpc -o "subformat=fixed,force_size=on" "$T/disk.raw" "$2"
}

mkdir "$T/merged"
cp -r "$T/a/." "$T/b/." "$T/merged/"
vhd_of "$T/merged" "$T/good.vhd"

out=$(scripts/check-image-cache.sh "$T/good.vhd" "$T/a" "$T/b") || fail "matching cache rejected"
assert_eq "4" "$out" "prints the number of files"

mkdir -p "$T/c/blob"
echo extra >"$T/c/blob/sha256-9"
assert_fails "a file is missing from the image" scripts/check-image-cache.sh "$T/good.vhd" "$T/a" "$T/b" "$T/c"
assert_contains "$OUTPUT" "missing: blob/sha256-9" "names the missing file"

assert_fails "the image holds a file nobody asked for" scripts/check-image-cache.sh "$T/good.vhd" "$T/a"
assert_contains "$OUTPUT" "unexpected: manifests/registry.example/web/digest/sha256-3" "names the extra file"

echo changed >"$T/merged/blob/sha256-2"
vhd_of "$T/merged" "$T/changed.vhd"
assert_fails "a file differs" scripts/check-image-cache.sh "$T/changed.vhd" "$T/a" "$T/b"
assert_contains "$OUTPUT" "blob/sha256-2" "names the file that differs"

# An empty file where content should be, the way a broken extraction fails.
: >"$T/merged/blob/sha256-2"
vhd_of "$T/merged" "$T/empty.vhd"
assert_fails "an empty file" scripts/check-image-cache.sh "$T/empty.vhd" "$T/a" "$T/b"

truncate -s 64MiB "$T/other.raw"
printf 'label: gpt\nsize=8MiB, name=OTHER\n' | sfdisk --quiet "$T/other.raw" >/dev/null
qemu-img convert -f raw -O vpc -o "subformat=fixed,force_size=on" "$T/other.raw" "$T/nocache.vhd"
assert_fails "no IMAGECACHE partition" scripts/check-image-cache.sh "$T/nocache.vhd" "$T/a"
assert_contains "$OUTPUT" "IMAGECACHE" "names the missing partition"
