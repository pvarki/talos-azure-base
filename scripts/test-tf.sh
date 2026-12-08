#!/usr/bin/env bash
# Usage: scripts/test-tf.sh   (from the repository root; `nix run .#test-tf`)
# The Terraform checks, run with terraform and again with tofu: formatting,
# then validate and test for the module, and validate for the example root
# and the publishing root, which have no tests of their own.
#
# The committed lock files hold both registries' entries, and each tool's
# init rewrites them to its own, so they are restored afterwards.
set -euo pipefail

module=modules/talos-single-node
roots=("$module" examples/azure-vm infra/image-publishing)
[[ -d $module ]] || { echo "run this from the repository root" >&2; exit 1; }

mkdir -p _out/tmp
backup=$(mktemp -d "$PWD/_out/tmp/test-tf.XXXXXX")
restore() {
  local i
  for i in "${!roots[@]}"; do cp "$backup/$i.lock.hcl" "${roots[$i]}/.terraform.lock.hcl"; done
}
for i in "${!roots[@]}"; do cp "${roots[$i]}/.terraform.lock.hcl" "$backup/$i.lock.hcl"; done
trap 'restore; rm -rf "$backup"' EXIT

for tf in terraform tofu; do
  echo "== $tf"
  restore
  "$tf" fmt -check -recursive
  for root in "${roots[@]}"; do
    "$tf" -chdir="$root" init -backend=false -input=false >/dev/null
    "$tf" -chdir="$root" validate
  done
  "$tf" -chdir="$module" test
done
