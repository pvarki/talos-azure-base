.PHONY: test test-docker render build

test:
	@tests/run.sh

test-docker:
	@tests/run.sh tests/docker

render:
	@scripts/render-manifests.sh

build:
	@scripts/build.sh
