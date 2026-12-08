.PHONY: test test-docker render

test:
	@tests/run.sh

test-docker:
	@tests/run.sh tests/docker

render:
	@scripts/render-manifests.sh
