.PHONY: test test-docker test-tf render build

test:
	@tests/run.sh

test-docker:
	@tests/run.sh tests/docker

render:
	@scripts/render-manifests.sh

build:
	@scripts/build.sh

# Terraform checks, run with terraform and again with tofu. The committed lock
# file holds both registries' entries, and each tool's init rewrites it to its
# own, so it is restored afterwards.
TF_MODULE := modules/talos-single-node
TF_LOCK := $(TF_MODULE)/.terraform.lock.hcl
test-tf:
	@set -e; mkdir -p _out/tmp; cp $(TF_LOCK) _out/tmp/tf.lock.hcl; \
	trap 'cp _out/tmp/tf.lock.hcl $(TF_LOCK)' EXIT; \
	for tf in terraform tofu; do \
	  echo "== $$tf"; \
	  cp _out/tmp/tf.lock.hcl $(TF_LOCK); \
	  $$tf fmt -check -recursive; \
	  $$tf -chdir=$(TF_MODULE) init -backend=false -input=false >/dev/null; \
	  $$tf -chdir=$(TF_MODULE) validate; \
	  $$tf -chdir=$(TF_MODULE) test; \
	done
