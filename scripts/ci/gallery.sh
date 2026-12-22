#!/usr/bin/env bash
set -euo pipefail

group=$(cut -d/ -f5 <<< "$TALOS_GALLERY_ID")
gallery=(--resource-group "$group" --gallery-name "${TALOS_GALLERY_ID##*/}")
ARCH=${ARCH:-amd64}
case "$ARCH" in
  amd64) suffix= ;;
  arm64) suffix=-arm64 ;;
  *) exit 1 ;;
esac
case "$GITHUB_EVENT_NAME" in
  pull_request) [[ "$EVENT_ACTION" == closed && -n "$PR" ]] || exit 1 ;;
  push) [[ "$1" == plain && "$ARCH" == amd64 ]] || exit 1 ;;
  workflow_dispatch) ;;
  *) exit 1 ;;
esac
if [[ -n "${PR:-}" ]]; then
  [[ "$PR" =~ ^[1-9][0-9]*$ ]] || exit 1
  channel=preview
  exclude=true
  prefix="pr$PR$suffix/"
else
  channel=release
  if [[ "$1" == plain ]]; then channel=plain; fi
  exclude=false
  prefix="$channel/"
fi
gallery+=(--gallery-image-definition "talos-$channel$suffix")
account=pvarkitalosrelease
if [[ "$channel" == preview ]]; then account=pvarkitalospreview; fi
storage=(--account-name "$account" --container-name vhds --auth-mode login)
versions=$(az sig image-version list "${gallery[@]}" -o json)

if [[ "$channel" == preview && "$EVENT_ACTION" == closed ]]; then
  # Require both the PR tag and the exact numeric prefix. Never delete releases.
  matches=$(jq -r --arg pr "$PR" '.[] | select(.tags.pr == $pr and
    (.name | test("^" + $pr + "[.][0-9]+[.][0-9]+$"))) | .name' <<< "$versions")
  while read -r version; do
    [[ -n "$version" ]] || continue
    az sig image-version delete "${gallery[@]}" --gallery-image-version "$version"
  done <<< "$matches"
  # A cancelled upload can leave a private page blob.
  az storage blob delete-batch --account-name "$account" --source vhds --auth-mode login --pattern "$prefix*.vhd"
  exit 0
fi

tags=("base=$TALOS_BASE" "module=$TALOS_MODULE")
if [[ "$channel" == plain ]]; then
  version=$(jq -er .image_version versions.json)
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
  name="talos-plain-$version-amd64"
else
  [[ "$OFFLINE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ && "$ONLINE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || exit 1
  name="opendefence-cloud-${VERSION:?}-$ARCH"
  tags+=("source=$HEAD_SHA" "offline=$OFFLINE_DIGEST" "online=$ONLINE_DIGEST")
fi
if [[ "$channel" == preview ]]; then
  [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+-pr${PR}$ ]] || exit 1
  current=$(gh api "repos/pvarki/opendefence-platform/pulls/$PR" --jq 'select(.state == "open") | .head.sha')
  if [[ "$current" != "$HEAD_SHA" ]]; then
    echo "Skipping stale preview for #$PR"
    exit 0
  fi
  version="$PR.$GITHUB_RUN_NUMBER.$GITHUB_RUN_ATTEMPT"
  tags+=("pr=$PR")
elif [[ "$channel" == release ]]; then
  [[ "$VERSION" =~ ^([0-9]{4})\.([0-9]{2})\.([0-9]+)$ ]] || exit 1
  # Keep older builds deployable when rebuilding the same release.
  series="${BASH_REMATCH[1]}${BASH_REMATCH[2]}.$((10#${BASH_REMATCH[3]}))"
  revision=$(jq -er --arg series "$series." '[.[] | .name | select(startswith($series)) |
    split(".")[2] | tonumber] | (max // 0) + 1' <<< "$versions")
  version="$series.$revision"
  tags+=("release=$VERSION")
fi
if jq -e --arg v "$version" 'any(.[]; .name == $v)' <<< "$versions" >/dev/null; then
  echo "Refusing to overwrite talos-$channel$suffix/$version" >&2
  exit 1
fi

blob="$prefix$name-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT.vhd"
trap 'az storage blob delete "${storage[@]}" --name "$blob" -o none' EXIT
time az storage blob upload "${storage[@]}" --type page --name "$blob" \
  --file "$RUNNER_TEMP/talos/out/azure-$ARCH.vhd" --max-connections 8 --no-progress -o none
state=$(az sig image-version create "${gallery[@]}" --gallery-image-version "$version" \
  --os-vhd-storage-account "${TALOS_GALLERY_ID%/providers/*}/providers/Microsoft.Storage/storageAccounts/$account" \
  --os-vhd-uri "https://$account.blob.core.windows.net/vhds/$blob" \
  --location northeurope --target-regions northeurope --exclude-from-latest "$exclude" \
  --tags "name=$name" "${tags[@]}" \
  --query provisioningState -o tsv)
[[ "$state" == Succeeded ]] || { echo "Image import returned $state" >&2; exit 1; }
if [[ "$channel" == preview ]]; then
  # Merge cleanup can finish while this version is still uploading.
  merged=$(gh api "repos/pvarki/opendefence-platform/pulls/$PR" --jq .merged)
  if [[ "$merged" == true ]]; then
    az sig image-version delete "${gallery[@]}" --gallery-image-version "$version"
    exit 0
  fi
fi
echo "- \`$name\` in \`$TALOS_GALLERY_ID/images/talos-$channel$suffix/versions/$version\`" >> "$GITHUB_STEP_SUMMARY"
