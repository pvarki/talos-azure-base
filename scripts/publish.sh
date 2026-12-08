#!/usr/bin/env bash
# Usage: scripts/publish.sh [--dry-run] VERSION
# Publishes _out/azure-amd64.vhd as gallery image version VERSION (a leading
# `v` is dropped, so a git tag can be passed as is). VERSION must be three
# numbers and equal image_version in versions.json.
#
# Uploads the VHD as page blob talos-azure-base-<version>.vhd, then creates
# the gallery image version from that blob, replicated to $AZURE_LOCATION
# only. Stops before uploading if the version already exists. azcopy reuses
# the existing `az login`.
#
# Reads AZURE_RESOURCE_GROUP, AZURE_STORAGE_ACCOUNT, AZURE_STORAGE_CONTAINER,
# AZURE_GALLERY_NAME, AZURE_IMAGE_DEFINITION and AZURE_LOCATION.
#
# --dry-run prints each az/azcopy command on stdout instead of running it,
# and treats the version as not yet existing, so it makes no network call.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

dry_run=
tag=
while (($#)); do
  case $1 in
    --dry-run) dry_run=1; shift ;;
    -*) echo "unknown argument [$1]" >&2; exit 2 ;;
    *)
      [[ -z "$tag" ]] || { echo "unexpected argument [$1]" >&2; exit 2; }
      tag=$1; shift ;;
  esac
done
[[ -n "$tag" ]] || { echo "usage: $0 [--dry-run] VERSION" >&2; exit 2; }

ver=${tag#v}
if [[ ! "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version [$tag] is not three numbers (X.Y.Z or vX.Y.Z)" >&2
  exit 1
fi
expected=$(version image_version)
if [[ "$ver" != "$expected" ]]; then
  echo "version [$tag] does not match image_version [$expected] in versions.json" >&2
  exit 1
fi

missing=()
for var in AZURE_RESOURCE_GROUP AZURE_STORAGE_ACCOUNT AZURE_STORAGE_CONTAINER \
  AZURE_GALLERY_NAME AZURE_IMAGE_DEFINITION AZURE_LOCATION; do
  [[ -n "${!var:-}" ]] || missing+=("$var")
done
if ((${#missing[@]})); then
  echo "missing environment variables: ${missing[*]}" >&2
  exit 1
fi

vhd=_out/azure-amd64.vhd
if ! "$REPO_ROOT/scripts/check-vhd.sh" "$REPO_ROOT/$vhd" >/dev/null; then
  echo "$vhd is not ready to publish; run make build" >&2
  exit 1
fi

blob=talos-azure-base-$ver.vhd
blob_url=https://$AZURE_STORAGE_ACCOUNT.blob.core.windows.net/$AZURE_STORAGE_CONTAINER/$blob
gallery_version=(
  --resource-group "$AZURE_RESOURCE_GROUP"
  --gallery-name "$AZURE_GALLERY_NAME"
  --gallery-image-definition "$AZURE_IMAGE_DEFINITION"
  --gallery-image-version "$ver"
)

# run CMD...: run CMD, or with --dry-run print it, shell-quoted, on stdout.
run() {
  if [[ -n "$dry_run" ]]; then
    local q
    printf -v q '%q ' "$@"
    echo "${q% }"
  else
    "$@"
  fi
}

# Exits 0 if the version exists, 1 if Azure reports it not found, and fails
# on any other error (an auth failure must not read as "not found").
version_exists() {
  if [[ -n "$dry_run" ]]; then
    run az sig image-version show "${gallery_version[@]}" --query id --output tsv
    return 1
  fi
  local err
  if err=$(run az sig image-version show "${gallery_version[@]}" \
    --query id --output tsv 2>&1 >/dev/null); then
    return 0
  fi
  if [[ "$err" == *ResourceNotFound* ]]; then
    return 1
  fi
  echo "$err" >&2
  echo "cannot tell whether gallery image version $ver exists" >&2
  exit 1
}

if version_exists; then
  echo "gallery image version $ver already exists in $AZURE_GALLERY_NAME/$AZURE_IMAGE_DEFINITION" >&2
  exit 1
fi

echo "==> uploading $vhd to $blob_url" >&2
run env AZCOPY_AUTO_LOGIN_TYPE=AZCLI azcopy copy "$REPO_ROOT/$vhd" "$blob_url" --blob-type PageBlob

echo "==> creating gallery image version $ver" >&2
run az sig image-version create "${gallery_version[@]}" \
  --location "$AZURE_LOCATION" \
  --os-vhd-storage-account "$AZURE_STORAGE_ACCOUNT" \
  --os-vhd-uri "$blob_url" \
  --target-regions "$AZURE_LOCATION"
