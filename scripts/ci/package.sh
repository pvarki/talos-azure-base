#!/usr/bin/env bash
# Resolve the pair once, then use immutable OCI references throughout.
set -euo pipefail

work=$1
export ARCH=${ARCH:-amd64}
mkdir -p "$work"
platform=pvarki/opendefence-platform
registry=ghcr.io/pvarki/opendefence-system
[[ "$GITHUB_EVENT_NAME" == workflow_dispatch ]] || exit 1
if [[ -n "$PR" ]]; then
  [[ "$PR" =~ ^[1-9][0-9]*$ && "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+-pr${PR}$ ]] || exit 1
  identity=(--certificate-identity "https://github.com/$platform/.github/workflows/pull_request.yml@refs/pull/$PR/merge")
else
  [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]+$ ]] || exit 1
  tag="v$VERSION"
  identity=(--certificate-identity-regexp "^https://github[.]com/$platform/[.]github/workflows/release[.]yml@refs/(tags/${tag//./[.]}|heads/main)$")
fi
if [[ -z "$PR" && "$GITHUB_REPOSITORY" == pvarki/talos-azure-base && -z "$OFFLINE_DIGEST" && -z "$ONLINE_DIGEST" ]]; then
  OFFLINE_DIGEST=$(zarf tools registry digest "$registry/zarf-offline-full/opendefence-cloud:$VERSION-$ARCH")
  ONLINE_DIGEST=$(zarf tools registry digest "$registry/zarf-online-full/opendefence-cloud:$VERSION-$ARCH")
fi
[[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ && "$OFFLINE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ && "$ONLINE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || exit 1
echo "Using OpenDefence $VERSION ($HEAD_SHA)"
for variant in online offline; do
  digest=$ONLINE_DIGEST
  if [[ "$variant" == offline ]]; then digest=$OFFLINE_DIGEST; fi
  mkdir "$work/$variant"
  time zarf package pull "oci://$registry/zarf-$variant-full/opendefence-cloud@$digest" --architecture "$ARCH" -o "$work/$variant"
  package="$work/$variant/zarf-package-opendefence-cloud-$ARCH-$VERSION.tar.zst"
  time zarf package verify "$package" --architecture "$ARCH" "${identity[@]}" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com
done
time uv run --no-project --python 3.14 python scripts/ci/cache.py "$work/input" "$VERSION" < "$package"
{
  echo "OFFLINE_DIGEST=$OFFLINE_DIGEST"
  echo "ONLINE_DIGEST=$ONLINE_DIGEST"
} >> "$GITHUB_ENV"
