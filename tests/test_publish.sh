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
assert_contains "$out" "az sig image-version list --resource-group rg-images --gallery-name talos_gallery --gallery-image-definition talos-azure-base" \
  "the existence check lists the definition's versions"
# The existence check, the upload and the version, in that order.
order=$(grep -oE '^(az sig image-version list|env AZCOPY_AUTO_LOGIN_TYPE=AZCLI azcopy copy|az sig image-version create)' <<<"$out")
assert_eq "az sig image-version list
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

# The real-run decision, against stubs. az and azcopy resolve to stubs in
# $T/stub that only log their arguments; nothing else is on PATH ahead of
# them and they call nothing, so no run can reach Azure. The stub az answers
# `sig image-version list` with $STUB_LIST_OUT and exit code $STUB_LIST_RC,
# accepts `sig image-version create`, and fails on anything else.
qemu-img convert -f raw -O vpc -o "subformat=fixed,force_size=on" "$T/good.raw" "$VHD"
STUB=$PWD/$T/stub
mkdir -p "$STUB"
cat >"$STUB/az" <<'STUB_EOF'
#!/bin/sh
echo "az $*" >>"$STUB_LOG"
case "$*" in
  "sig image-version list "*)
    if [ "$STUB_LIST_RC" != 0 ]; then
      echo "ERROR: (ResourceNotFound) gallery not found" >&2
      exit "$STUB_LIST_RC"
    fi
    echo "$STUB_LIST_OUT" ;;
  "sig image-version create "*) ;;
  *) echo "stub az: unexpected call" >&2; exit 99 ;;
esac
STUB_EOF
printf '#!/bin/sh\necho "azcopy $*" >>"$STUB_LOG"\n' >"$STUB/azcopy"
chmod +x "$STUB/az" "$STUB/azcopy"
LOG=$T/stub.log
stub_publish() {
  rm -f "$LOG"
  touch "$LOG"
  env "${AZ_ENV[@]}" PATH="$STUB:$PATH" STUB_LOG="$PWD/$LOG" STUB_LIST_OUT="$1" STUB_LIST_RC="$2" \
    scripts/publish.sh "v$V"
}

assert_fails "existing version stops the run" stub_publish 1 0
assert_contains "$OUTPUT" "already exists" "says the version exists"
assert_not_contains "$(<"$LOG")" "azcopy" "nothing is uploaded when the version exists"
assert_not_contains "$(<"$LOG")" "image-version create" "no create when the version exists"

assert_fails "list failure stops the run" stub_publish "" 3
assert_contains "$OUTPUT" "gallery not found" "passes az's message on"
assert_not_contains "$(<"$LOG")" "azcopy" "nothing is uploaded when the check fails"
assert_not_contains "$(<"$LOG")" "image-version create" "no create when the check fails"

stub_publish 0 0 >/dev/null 2>&1 || fail "publish of a new version failed against the stubs: $(<"$LOG")"
order=$(grep -oE '^(az sig image-version list|azcopy copy|az sig image-version create)' "$LOG")
assert_eq "az sig image-version list
azcopy copy
az sig image-version create" "$order" "a new version is checked, uploaded, then created"
assert_contains "$(<"$LOG")" "--query [?name=='$V'] | length(@)" "the check counts versions by exact name"
