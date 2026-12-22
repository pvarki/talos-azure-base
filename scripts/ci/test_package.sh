#!/usr/bin/env bash
# Resolve releases and inspect the pull requests without network access.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REPOSITORY=pvarki/talos-azure-base
export GITHUB_OUTPUT="$tmp/outputs" ARCHITECTURE
ARCHITECTURE=$(yq '.on.workflow_dispatch.inputs.architecture.default' .github/workflows/publish.yml)
[[ $(yq '.on.workflow_dispatch.inputs.variant.default' .github/workflows/publish.yml) == cached ]] || exit 1
export OFFLINE_DIGEST='' ONLINE_DIGEST=''
export GITHUB_ENV="$tmp/env"
export sha digest
sha=$(printf '%040d' 1)
digest="sha256:$(printf '%064d' 2)"
gh() {
  case "$2" in
    repos/pvarki/opendefence-platform/releases/latest) echo v2026.12.7 ;;
    repos/pvarki/opendefence-platform/releases/tags/v2026.08.1) echo v2026.08.1 ;;
    repos/pvarki/opendefence-platform/pulls/181) echo "${current-$sha}" ;;
    "repos/pvarki/opendefence-platform/actions/workflows/pull_request.yml/runs?event=pull_request&status=success&head_sha=$sha")
      echo "$workflow_runs" ;;
    download)
      [[ "$*" == "run download 42 --repo pvarki/opendefence-platform --name zarf-preview-$expected-2 --dir "* ]] || return 1
      echo "$record" > "${!#}/preview.json" ;;
    repos/pvarki/opendefence-platform/commits/v*) echo "$sha" ;;
    *) return 1 ;;
  esac
}
zarf() {
  case "$1 $2" in
    "tools registry") [[ "$GITHUB_REPOSITORY" == pvarki/talos-azure-base && "$4" == *":$expected-$ARCH" ]] || return 1; echo "$digest" ;;
    "package pull")
      [[ "$3" == *"@$digest" && "$5" == "$ARCH" ]] || return 1
      touch "$7/zarf-package-opendefence-cloud-$5-$expected.tar.zst"
      ;;
    "package verify")
      [[ -f "$3" && "$7" == *"$signer"* && -z "${bad:-}" ]] ;;
    *) return 1 ;;
  esac
}
uv() { [[ "${!#}" == "$expected" ]]; }
export -f gh zarf uv

resolve=scripts/ci/resolve.sh
digests='{}'
selected() {
  : > "$GITHUB_OUTPUT"
  VERSION=$1 "$resolve"
  [[ $(cat "$GITHUB_OUTPUT") == "architectures=$2
version=$expected
head_sha=$sha
pr=${3:-}
digests=$digests" ]] || exit 1
}

export expected=2026.12.7
selected '' '["amd64","arm64"]'
export expected=2026.08.1
ARCHITECTURE=amd64 selected v2026.08.1 '["amd64"]'
ARCHITECTURE=arm64 selected "$expected-arm64" '["arm64"]'
GITHUB_REPOSITORY=pvarki/opendefence-platform GITHUB_REF_NAME=v2026.08.1 selected "$expected" '["amd64","arm64"]'
if GITHUB_REPOSITORY=pvarki/opendefence-platform GITHUB_REF_NAME=v2026.08.2 VERSION="$expected" "$resolve"; then exit 1; fi
if ARCHITECTURE=other VERSION='' "$resolve"; then exit 1; fi
if ARCHITECTURE=amd64 VERSION="$expected-arm64" "$resolve"; then exit 1; fi

export HEAD_SHA="$sha" PR='' signer='release[.]yml' VERSION="$expected"
for ARCH in amd64 arm64; do
  export ARCH
  scripts/ci/package.sh "$tmp/release-$ARCH"
  GITHUB_REPOSITORY=pvarki/opendefence-platform OFFLINE_DIGEST="$digest" ONLINE_DIGEST="$digest" \
    scripts/ci/package.sh "$tmp/pinned-$ARCH"
done
if GITHUB_REPOSITORY=pvarki/opendefence-platform scripts/ci/package.sh "$tmp/missing"; then exit 1; fi
if bad=true scripts/ci/package.sh "$tmp/bad"; then exit 1; fi
if OFFLINE_DIGEST="$digest" scripts/ci/package.sh "$tmp/partial"; then exit 1; fi
export expected=2026.08.1-pr181 signer='pull_request.yml@refs/pull/181/merge'
export workflow_runs='{"workflow_runs":[{"id":42,"run_attempt":2,"head_repository":{"full_name":"pvarki/opendefence-platform"},"pull_requests":[{"number":181}]}]}'
digests=$(jq -nc 'def digest($n): "sha256:" + ("0" * 63) + $n;
  {amd64_online:digest("1"), amd64_offline:digest("2"), arm64_online:digest("3"), arm64_offline:digest("4")}')
export record
record=$(jq -c --arg head "$sha" --arg version "$expected" '. + {head:$head, version:$version}' <<< "$digests")
for invalid in '.head="old"' '.version="other"' 'del(.arm64_online)' '.amd64_offline="invalid"'; do
  if record=$(jq "$invalid" <<< "$record") VERSION="$expected" "$resolve"; then exit 1; fi
done
if workflow_runs='{"workflow_runs":[]}' VERSION="$expected" "$resolve"; then exit 1; fi
selected "$expected" '["amd64","arm64"]' 181
selected "$expected-amd64" '["amd64","arm64"]' 181
ARCHITECTURE=arm64 selected "$expected" '["arm64"]' 181
if current='' VERSION="$expected" "$resolve"; then exit 1; fi
if GITHUB_EVENT_NAME=pull_request VERSION="$expected" "$resolve"; then exit 1; fi
if VERSION="$expected" scripts/ci/package.sh "$tmp/not-release"; then exit 1; fi
export VERSION="$expected" PR=181
if scripts/ci/package.sh "$tmp/no-manifest"; then exit 1; fi
export OFFLINE_DIGEST="$digest" ONLINE_DIGEST="$digest"
for ARCH in amd64 arm64; do
  scripts/ci/package.sh "$tmp/preview-$ARCH"
done
