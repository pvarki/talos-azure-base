source "$(dirname "$0")/lib.sh"
source scripts/lib.sh

T=_out/tmp/test_publish
VHD=_out/azure-amd64.vhd
# A real build may sit at $VHD (12 GB, sparse). Move it aside on the same
# filesystem and put it back on exit, even when the test is interrupted.
BACKUP=$VHD.test-publish-backup
[[ ! -e "$BACKUP" ]] || fail "$BACKUP exists, left by an earlier run: restore it to $VHD first"
rm -rf "$T"
mkdir -p "$T"
moved=
if [[ -e "$VHD" ]]; then
  mv "$VHD" "$BACKUP"
  moved=1
fi
restore() {
  rm -rf "$T"
  rm -f "$VHD"
  if [[ -n "$moved" ]]; then mv "$BACKUP" "$VHD"; fi
}
trap restore EXIT

# The fixture recipe of test_check_vhd.sh: a fixed VHD with an IMAGECACHE partition.
truncate -s 64MiB "$T/good.raw"
printf 'label: gpt\nsize=8MiB, name=IMAGECACHE\n' | sfdisk --quiet "$T/good.raw" >/dev/null
qemu-img convert -f raw -O vpc -o "subformat=fixed,force_size=on" "$T/good.raw" "$VHD"

AZ_ENV=(
  AZURE_RESOURCE_GROUP=rg-images
  AZURE_STORAGE_ACCOUNT=talosimages
  AZURE_STORAGE_CONTAINER=vhds
  AZURE_GALLERY_NAME=talos_gallery
  AZURE_IMAGE_DEFINITION=talos-azure-base
  AZURE_LOCATION=westeurope
)

V=$(version image_version)
out=$(env "${AZ_ENV[@]}" scripts/publish.sh --dry-run "v$V" 2>/dev/null) || fail "valid publish rejected"
assert_contains "$out" "--blob-type PageBlob" "uploads a page blob"
assert_contains "$out" "talos-azure-base-$V.vhd" "blob named after the version"
assert_contains "$out" "az sig image-version create" "creates the gallery version"
assert_contains "$out" "--gallery-image-version $V" "version has no leading v"
assert_contains "$out" "--os-vhd-uri https://talosimages.blob.core.windows.net/vhds/talos-azure-base-$V.vhd" "sourced from the blob"
assert_contains "$out" "--os-vhd-storage-account talosimages" "storage account by name"
assert_contains "$out" "--target-regions westeurope" "replicated to the gallery's region"
assert_contains "$out" "AZCOPY_AUTO_LOGIN_TYPE=AZCLI" "azcopy reuses the az login"
assert_not_contains "$out" "--gallery-image-version v" "no leading v anywhere"
# The existence check, the upload and the version, in that order.
order=$(grep -oE '^(az sig image-version show|env AZCOPY_AUTO_LOGIN_TYPE=AZCLI azcopy copy|az sig image-version create)' <<<"$out")
assert_eq "az sig image-version show
env AZCOPY_AUTO_LOGIN_TYPE=AZCLI azcopy copy
az sig image-version create" "$order" "commands run in order"

out=$(env "${AZ_ENV[@]}" scripts/publish.sh --dry-run "$V" 2>/dev/null) || fail "version without v rejected"
assert_contains "$out" "--gallery-image-version $V" "bare version accepted"

# review focus 2
assert_fails "tag disagrees with versions.json" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run v9.9.9
assert_contains "$OUTPUT" "versions.json" "says where the mismatch is"
assert_not_contains "$OUTPUT" "azcopy" "nothing is uploaded on a mismatch"
assert_fails "not three numbers" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run v1.2
assert_contains "$OUTPUT" "v1.2" "names the bad version"
assert_fails "no version" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run
# Only AZURE_GALLERY_NAME is missing. env takes -u only before assignments,
# so a second env removes it from the full set.
assert_fails "missing env" env "${AZ_ENV[@]}" env -u AZURE_GALLERY_NAME scripts/publish.sh --dry-run "v$V"
assert_contains "$OUTPUT" "AZURE_GALLERY_NAME" "names the missing variable"
assert_not_contains "$OUTPUT" "azcopy" "nothing is uploaded without the environment"
assert_fails "two missing" env "${AZ_ENV[@]}" env -u AZURE_GALLERY_NAME -u AZURE_LOCATION \
  scripts/publish.sh --dry-run "v$V"
assert_contains "$OUTPUT" "AZURE_GALLERY_NAME" "names the first missing variable"
assert_contains "$OUTPUT" "AZURE_LOCATION" "names every missing variable"
rm "$VHD"
assert_fails "no VHD" env "${AZ_ENV[@]}" scripts/publish.sh --dry-run "v$V"
assert_contains "$OUTPUT" "$VHD" "names the missing VHD"
assert_not_contains "$OUTPUT" "azcopy" "nothing is uploaded without a VHD"

# make passes VERSION to the script as one argument, never as shell syntax.
# az and azcopy resolve to stubs that fail loudly, so nothing reaches Azure.
mkdir -p "$T/bin"
for tool in az azcopy; do
  printf '#!/bin/sh\necho "STUB %s CALLED" >&2\nexit 99\n' "$tool" >"$T/bin/$tool"
  chmod +x "$T/bin/$tool"
done
assert_fails "injected version rejected" env "${AZ_ENV[@]}" PATH="$PWD/$T/bin:$PATH" \
  make -s publish VERSION='0.0.0; echo INJECTED'
! grep -qx INJECTED <<<"$OUTPUT" || fail "injected command ran: [$OUTPUT]"
assert_not_contains "$OUTPUT" "STUB" "no az or azcopy call"
assert_contains "$OUTPUT" "is not three numbers" "rejected as a malformed version"
