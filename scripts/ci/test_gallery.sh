#!/usr/bin/env bash
# Exercise gallery selection without Azure credentials.
set -euo pipefail
export GITHUB_EVENT_NAME=workflow_dispatch EVENT_ACTION="" PR=176
export GITHUB_RUN_NUMBER=8 GITHUB_RUN_ATTEMPT=2 GITHUB_RUN_ID=1234
export GITHUB_REPOSITORY=pvarki/opendefence-platform HEAD_SHA=abc
export RUNNER_TEMP=/tmp GITHUB_STEP_SUMMARY=/dev/null
export TALOS_GALLERY_ID=/subscriptions/sub/resourceGroups/rg/providers/Microsoft.Compute/galleries/opendefence
export TALOS_MODULE=abc TALOS_BASE=def VERSION=2026.08.1-pr176
export OFFLINE_DIGEST ONLINE_DIGEST
OFFLINE_DIGEST="sha256:$(printf '%064d' 1)"
ONLINE_DIGEST="sha256:$(printf '%064d' 2)"
gh() {
  [[ "$2" == "repos/pvarki/opendefence-platform/pulls/$PR" ]] || return 1
  if [[ "$4" == .merged ]]; then echo "${merged_after_upload:-false}"; return; fi
  jq -nr --arg sha "${current:-$HEAD_SHA}" --arg state "${pr_state:-open}" \
    "{state: \$state, base: {ref: \"feat/parent\"}, head: {sha: \$sha}} | $4"
}
az() {
  case "$1 $2 $3" in
    "sig image-version list")
      if [[ -n "${existing:-}" ]]; then echo "$existing"; return; fi
      echo '[{"name":"176.2.1","tags":{"pr":"176"}},{"name":"1760.2.1","tags":{"pr":"1760"}},
             {"name":"176.3.2","tags":{"pr":"17"}},{"name":"17.8.1","tags":{"pr":"176"}}]' ;;
    "sig image-version create") echo "$*" >&3; echo "${state:-Succeeded}" ;;
    "sig image-version delete"|"storage blob upload"|"storage blob delete"|"storage blob delete-batch") echo "$*" >&3 ;;
    *) exit 1 ;;
  esac
}
export -f gh az
gallery=scripts/ci/gallery.sh
preview=$("$gallery" cached 3>&1)
[[ "$preview" == *"talos-preview --gallery-image-version 176.8.2 "*"pvarkitalospreview"*"--exclude-from-latest true "*"name=opendefence-cloud-2026.08.1-pr176-amd64 "*"pr=176"* ]] || exit 1
[[ "$preview" != *"sig image-version delete"* ]] || exit 1
race=$(merged_after_upload=true "$gallery" cached 3>&1)
[[ "$race" == *"sig image-version create"*"sig image-version delete"*"talos-preview --gallery-image-version 176.8.2"* ]] || exit 1
[[ $(grep -c '^sig image-version delete ' <<< "$race") == 1 && "$race" != *"delete-batch"* ]] || exit 1
[[ $(current=newer "$gallery" 3>&1) == "Skipping stale preview for #176" ]] || exit 1
[[ $(pr_state=closed "$gallery" 3>&1) == "Skipping stale preview for #176" ]] || exit 1
if state=Failed "$gallery" 3>/dev/null; then exit 1; fi
if GITHUB_RUN_NUMBER=2 GITHUB_RUN_ATTEMPT=1 "$gallery" 3>/dev/null; then exit 1; fi
if GITHUB_EVENT_NAME=pull_request EVENT_ACTION=synchronize "$gallery" cached 3>/dev/null; then exit 1; fi
release=$(PR="" VERSION=2026.08.1 "$gallery" cached 3>&1)
[[ "$release" == *"talos-release --gallery-image-version 202608.1.1 "*"pvarkitalosrelease"*"--exclude-from-latest false "* ]] || exit 1
cleanup=$(GITHUB_EVENT_NAME=pull_request EVENT_ACTION=closed "$gallery" 3>&1)
[[ "$cleanup" == 'sig image-version delete --resource-group rg --gallery-name opendefence --gallery-image-definition talos-preview --gallery-image-version 176.2.1
storage blob delete-batch --account-name pvarkitalospreview --source vhds --auth-mode login --pattern pr176/*.vhd' ]] || exit 1
again=$(PR="" VERSION=2026.08.1 existing='[{"name":"202608.1.2"},{"name":"202608.11.3"}]' "$gallery" cached 3>&1)
[[ "$again" == *"talos-release --gallery-image-version 202608.1.3 "* ]] || exit 1
version=$(jq -er .image_version versions.json)
for arch in amd64 arm64; do
  definition=talos-plain
  if [[ "$arch" == arm64 ]]; then definition=talos-plain-arm64; fi
  plain=$(PR="" ARCH="$arch" GITHUB_EVENT_NAME=push OFFLINE_DIGEST='' ONLINE_DIGEST='' "$gallery" plain 3>&1)
  [[ "$plain" == *"--file $RUNNER_TEMP/talos/out/azure-$arch.vhd "* ]] || exit 1
  [[ "$plain" == *"--gallery-image-definition $definition --gallery-image-version $version "* ]] || exit 1
  [[ "$plain" == *"name=talos-plain-$version-$arch base=def module=abc"* ]] || exit 1
  [[ "$plain" != *"offline="* && "$plain" != *"online="* ]] || exit 1
  if PR="" ARCH="$arch" existing="[{\"name\":\"$version\"}]" "$gallery" plain 3>/dev/null; then exit 1; fi
done
arm=$(ARCH=arm64 "$gallery" cached 3>&1)
[[ "$arm" == *"talos-preview-arm64 --gallery-image-version 176.8.2 "*"pvarkitalospreview"*"pr176-arm64/opendefence-cloud-2026.08.1-pr176-arm64-"*"--exclude-from-latest true "* ]] || exit 1
cleanup=$(ARCH=arm64 GITHUB_EVENT_NAME=pull_request EVENT_ACTION=closed "$gallery" 3>&1)
[[ "$cleanup" == *"talos-preview-arm64 --gallery-image-version 176.2.1"*"--pattern pr176-arm64/*.vhd" ]] || exit 1
arm_release=$(PR="" ARCH=arm64 VERSION=2026.08.1 "$gallery" cached 3>&1)
[[ "$arm_release" == *"talos-release-arm64 --gallery-image-version 202608.1.1 "*"pvarkitalosrelease"*"--exclude-from-latest false "* ]] || exit 1
if ARCH=other "$gallery" cached 3>/dev/null; then exit 1; fi
if GITHUB_EVENT_NAME=push "$gallery" cached 3>/dev/null; then exit 1; fi
