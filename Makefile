.PHONY: test test-docker test-tf render build publish

test:
	@tests/run.sh

test-docker:
	@tests/run.sh tests/docker

render:
	@scripts/render-manifests.sh

build:
	@scripts/build.sh

# make publish VERSION=vX.Y.Z
# The recipe reads VERSION from its environment (make exports command-line
# variables), so the value is never parsed as shell syntax.
publish:
	@scripts/publish.sh "$$VERSION"

# Terraform checks, run with terraform and again with tofu. The committed lock
# files hold both registries' entries, and each tool's init rewrites them to its
# own, so they are restored afterwards. The example root and the publishing
# root have no tests of their own, only validate.
TF_MODULE := modules/talos-single-node
TF_LOCK := $(TF_MODULE)/.terraform.lock.hcl
TF_EXAMPLE := examples/azure-vm
TF_EXAMPLE_LOCK := $(TF_EXAMPLE)/.terraform.lock.hcl
TF_PUBLISH := infra/image-publishing
TF_PUBLISH_LOCK := $(TF_PUBLISH)/.terraform.lock.hcl
test-tf:
	@set -e; mkdir -p _out/tmp; \
	cp $(TF_LOCK) _out/tmp/tf.lock.hcl; cp $(TF_EXAMPLE_LOCK) _out/tmp/tf-example.lock.hcl; \
	cp $(TF_PUBLISH_LOCK) _out/tmp/tf-publish.lock.hcl; \
	trap 'cp _out/tmp/tf.lock.hcl $(TF_LOCK); cp _out/tmp/tf-example.lock.hcl $(TF_EXAMPLE_LOCK); cp _out/tmp/tf-publish.lock.hcl $(TF_PUBLISH_LOCK)' EXIT; \
	for tf in terraform tofu; do \
	  echo "== $$tf"; \
	  cp _out/tmp/tf.lock.hcl $(TF_LOCK); \
	  cp _out/tmp/tf-example.lock.hcl $(TF_EXAMPLE_LOCK); \
	  cp _out/tmp/tf-publish.lock.hcl $(TF_PUBLISH_LOCK); \
	  $$tf fmt -check -recursive; \
	  $$tf -chdir=$(TF_MODULE) init -backend=false -input=false >/dev/null; \
	  $$tf -chdir=$(TF_MODULE) validate; \
	  $$tf -chdir=$(TF_MODULE) test; \
	  $$tf -chdir=$(TF_EXAMPLE) init -backend=false -input=false >/dev/null; \
	  $$tf -chdir=$(TF_EXAMPLE) validate; \
	  $$tf -chdir=$(TF_PUBLISH) init -backend=false -input=false >/dev/null; \
	  $$tf -chdir=$(TF_PUBLISH) validate; \
	done
