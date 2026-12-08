#!/usr/bin/env bash
# Usage: scripts/publish.sh [--dry-run] --vhd FILE VERSION
# Publishes the VHD at FILE as gallery image version VERSION (a leading `v` is
# dropped, so a git tag can be passed as is). VERSION must be three numbers
# and equal image_version in versions.json. `nix run .#publish` runs this
# with the image it has just built.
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
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

dry_run=
tag=
vhd=
while (($#)); do
  case $1 in
    --dry-run) dry_run=1; shift ;;
    --vhd)
      (($# >= 2)) || { echo "--vhd needs a file" >&2; exit 2; }
      vhd=$2; shift 2 ;;
    -*) echo "unknown argument [$1]" >&2; exit 2 ;;
    *)
      [[ -z "$tag" ]] || { echo "unexpected argument [$1]" >&2; exit 2; }
      tag=$1; shift ;;
  esac
done
[[ -n "$tag" && -n "$vhd" ]] || { echo "usage: $0 [--dry-run] --vhd FILE VERSION" >&2; exit 2; }

ver=${tag#v}
if [[ ! "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version [$tag] is not three numbers (X.Y.Z or vX.Y.Z)" >&2
  exit 1
fi
expected=$(jq -er .image_version "$REPO_ROOT/versions.json")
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

if ! bash "$REPO_ROOT/scripts/check-vhd.sh" "$vhd" >/dev/null; then
  echo "$vhd is not ready to publish; build it with: nix build .#vhd" >&2
  exit 1
fi

blob=talos-azure-base-$ver.vhd
blob_url=https://$AZURE_STORAGE_ACCOUNT.blob.core.windows.net/$AZURE_STORAGE_CONTAINER/$blob
gallery=(
  --resource-group "$AZURE_RESOURCE_GROUP"
  --gallery-name "$AZURE_GALLERY_NAME"
  --gallery-image-definition "$AZURE_IMAGE_DEFINITION"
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

# Exits 0 if the version exists and 1 if it does not. Counts the definition's
# versions with that name, so no error text is matched: if the list itself
# fails (no such gallery or definition, no access), az's message is shown and
# the run stops before anything is uploaded.
version_exists() {
  local list=(az sig image-version list "${gallery[@]}" --query "[?name=='$ver'] | length(@)" --output tsv)
  if [[ -n "$dry_run" ]]; then
    run "${list[@]}"
    return 1
  fi
  local count
  if ! count=$(run "${list[@]}"); then
    echo "cannot tell whether gallery image version $ver exists" >&2
    exit 1
  fi
  [[ "$count" != 0 ]]
}

if version_exists; then
  echo "gallery image version $ver already exists in $AZURE_GALLERY_NAME/$AZURE_IMAGE_DEFINITION" >&2
  exit 1
fi

echo "==> uploading $vhd to $blob_url" >&2
run env AZCOPY_AUTO_LOGIN_TYPE=AZCLI azcopy copy "$vhd" "$blob_url" --blob-type PageBlob

echo "==> creating gallery image version $ver" >&2
run az sig image-version create "${gallery[@]}" --gallery-image-version "$ver" \
  --location "$AZURE_LOCATION" \
  --os-vhd-storage-account "$AZURE_STORAGE_ACCOUNT" \
  --os-vhd-uri "$blob_url" \
  --target-regions "$AZURE_LOCATION"
