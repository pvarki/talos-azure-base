#!/usr/bin/env bash
# Resolve latest and the PR head once so both architectures use the same source.
set -euo pipefail
platform=pvarki/opendefence-platform
[[ "$GITHUB_EVENT_NAME" == workflow_dispatch ]] || exit 1
if [[ "$GITHUB_REPOSITORY" == "$platform" ]]; then
  [[ "$GITHUB_REF_NAME" == "v$VERSION" && "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+$ ]] || exit 1
fi

case "$ARCHITECTURE" in
  both) architectures='["amd64","arm64"]' ;;
  amd64) architectures='["amd64"]' ;;
  arm64) architectures='["arm64"]' ;;
  *) exit 1 ;;
esac
if [[ "$VERSION" =~ ^(.+)-(amd64|arm64)$ ]]; then
  VERSION=${BASH_REMATCH[1]}
  [[ "$ARCHITECTURE" == both || "$ARCHITECTURE" == "${BASH_REMATCH[2]}" ]] || exit 1
fi

PR=
digests='{}'
if [[ "$VERSION" == *-pr* ]]; then
  [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+-pr([1-9][0-9]*)$ ]] || exit 1
  PR=${BASH_REMATCH[1]}
  HEAD_SHA=$(gh api "repos/$platform/pulls/$PR" --jq 'select(.state == "open" and .head.repo.full_name == "pvarki/opendefence-platform") | .head.sha')
  [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || exit 1

  # Select once for the whole matrix. A rerun must use its own completed upload.
  runs="repos/$platform/actions/workflows/pull_request.yml/runs"
  run=$(gh api "$runs?event=pull_request&status=success&head_sha=$HEAD_SHA" |
    jq -er --arg repo "$platform" --argjson pr "$PR" '
      first(.workflow_runs[] | select(.head_repository.full_name == $repo and
        any(.pull_requests[]; .number == $pr)) | "\(.id) \(.run_attempt)")') || {
    echo "No successful platform preview for PR #$PR at $HEAD_SHA" >&2
    exit 1
  }
  read -r id attempt <<< "$run"
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  gh run download "$id" --repo "$platform" --name "zarf-preview-$VERSION-$attempt" --dir "$dir"
  digests=$(jq -ces --arg head "$HEAD_SHA" --arg version "$VERSION" '
    select(length == 1) | .[0] | select(.head == $head and .version == $version) |
    {amd64_online, amd64_offline, arm64_online, arm64_offline} |
    select(all(.[]; type == "string" and test("^sha256:[0-9a-f]{64}$")))
  ' "$dir/preview.json") || {
    echo "Invalid preview record for $VERSION at $HEAD_SHA" >&2
    exit 1
  }
else
  release=latest
  if [[ -n "$VERSION" && "$VERSION" != latest ]]; then
    [[ "$VERSION" =~ ^v?[0-9]{4}\.[0-9]{2}\.[0-9]+$ ]] || exit 1
    release="tags/v${VERSION#v}"
  fi
  tag=$(gh api "repos/$platform/releases/$release" --jq 'select(.draft == false and .prerelease == false) | .tag_name')
  [[ "$tag" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]+$ ]] || exit 1
  [[ "$release" == latest || "$release" == "tags/$tag" ]] || exit 1
  VERSION=${tag#v}
  HEAD_SHA=$(gh api "repos/$platform/commits/$tag" --jq .sha)
fi
[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || exit 1
{
  echo "architectures=$architectures"
  echo "version=$VERSION"
  echo "head_sha=$HEAD_SHA"
  echo "pr=$PR"
  echo "digests=$digests"
} >> "$GITHUB_OUTPUT"
