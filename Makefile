# Copyright 2017 The Kubernetes Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Add the following 'help' target to your Makefile
# And add help text after each target name starting with '\#\#'

.DEFAULT_GOAL:=help

.EXPORT_ALL_VARIABLES:

ifndef VERBOSE
.SILENT:
endif

# set default shell
SHELL=/bin/bash -o pipefail -o errexit

# Use the 0.0 tag for testing, it shouldn't clobber any release builds
TAG ?= $(shell cat TAG)

# The env below is called GO_VERSION and not GOLANG_VERSION because
# the gcb image we use to build already defines GOLANG_VERSION and is a
# really old version
GO_VERSION ?= $(shell cat GOLANG_VERSION)
# The exact Go version is pinned above. Use its Alpine variant without pinning
# an independently retired Alpine series. CI verifies the image is resolvable
# and compiles natively with the same Go version and shared build script.
GO_BUILD_IMAGE ?= golang:$(GO_VERSION)-alpine
E2E_BASE_IMAGE ?= $(shell cat test/e2e-image/E2E_BASE_IMAGE)
CERTGEN_IMAGE ?= ghcr.io/forkline/ingress-nginx/kube-webhook-certgen:$(shell cat images/kube-webhook-certgen/TAG)
# Local/CI image builds reuse layers by default. Release builds explicitly
# refresh OS packages and callers can opt out of caching for security changes.
IMAGE_BUILD_FLAGS ?=
CERTGEN_CACHE_FLAGS ?=
RELEASE_BUILD_TARGET ?= build

# e2e settings
# Allow limiting the scope of the e2e tests. By default run everything
FOCUS ?=
# number of parallel test
E2E_NODES ?= 7
# run e2e test suite with tests that check for memory leaks? (default is false)
E2E_CHECK_LEAKS ?=

REPO_INFO ?= $(shell git config --get remote.origin.url)
COMMIT_SHA ?= git-$(shell git rev-parse --short HEAD)
BUILD_ID ?= "UNSET"

PKG = k8s.io/ingress-nginx

# Image-only targets must not require Go or trigger automatic toolchain downloads.
# Resolve the host architecture once, independently of the installed Go version.
HOST_MACHINE := $(shell uname -m)
ARCH_MAP_x86_64 := amd64
ARCH_MAP_aarch64 := arm64
ARCH_MAP_i386 := 386
ARCH_MAP_i486 := 386
ARCH_MAP_i586 := 386
ARCH_MAP_i686 := 386
ARCH_MAP_armv5l := arm
ARCH_MAP_armv6l := arm
ARCH_MAP_armv7l := arm
ARCH_MAP_armv8l := arm
ARCH_MAP_riscv64gc := riscv64
HOST_ARCH := $(or $(ARCH_MAP_$(HOST_MACHINE)),$(HOST_MACHINE))
ARCH ?= $(HOST_ARCH)
ifeq ($(ARCH),)
    $(error mandatory variable ARCH is empty; set ARCH explicitly)
endif

ifneq ($(PLATFORM),)
	PLATFORM_FLAG="--platform"
endif

REGISTRY ?= ghcr.io/forkline/ingress-nginx

BASE_IMAGE ?= $(shell cat NGINX_BASE)

GOARCH=$(ARCH)

help:  ## Display this help
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z0-9_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

.PHONY: image
image: ## Build image for a particular arch.
	echo "Building docker image ($(ARCH))..."
	docker build \
		--platform $(if $(PLATFORM),$(PLATFORM),linux/$(ARCH)) \
		$(IMAGE_BUILD_FLAGS) \
		--build-arg BASE_IMAGE="$(BASE_IMAGE)" \
		--build-arg VERSION="$(TAG)" \
		--build-arg TARGETARCH="$(ARCH)" \
		--build-arg COMMIT_SHA="$(COMMIT_SHA)" \
		--build-arg BUILD_ID="$(BUILD_ID)" \
		-t $(REGISTRY)/controller:$(TAG) rootfs

.PHONY: gosec
gosec:
	docker run --rm -it -w /source/ -v "$(pwd)"/:/source securego/gosec:2.11.0 -exclude=G109,G601,G104,G204,G304,G306,G307 -tests=false -exclude-dir=test -exclude-dir=images/  -exclude-dir=docs/ /source/...

.PHONY: image-chroot
image-chroot: ## Build image for a particular arch.
	echo "Building docker image ($(ARCH))..."
	docker build \
		--platform $(if $(PLATFORM),$(PLATFORM),linux/$(ARCH)) \
		$(IMAGE_BUILD_FLAGS) \
		--build-arg BASE_IMAGE="$(BASE_IMAGE)" \
		--build-arg VERSION="$(TAG)" \
		--build-arg TARGETARCH="$(ARCH)" \
		--build-arg COMMIT_SHA="$(COMMIT_SHA)" \
		--build-arg BUILD_ID="$(BUILD_ID)" \
		-t $(REGISTRY)/controller-chroot:$(TAG) rootfs -f rootfs/Dockerfile-chroot

.PHONY: clean-image
clean-image: ## Removes local image
	echo "removing old image $(REGISTRY)/controller:$(TAG)"
	@docker rmi -f $(REGISTRY)/controller:$(TAG) || true


.PHONY: clean-chroot-image
clean-chroot-image: ## Removes local image
	echo "removing old image $(REGISTRY)/controller-chroot:$(TAG)"
	@docker rmi -f $(REGISTRY)/controller-chroot:$(TAG) || true


.PHONY: build
build:  ## Build ingress controller, debug tool and pre-stop hook.
	E2E_IMAGE=$(GO_BUILD_IMAGE) USE_SHELL=/bin/sh build/run-in-docker.sh \
		MAC_OS=$(MAC_OS) \
		PKG=$(PKG) \
		ARCH=$(ARCH) \
		COMMIT_SHA=$(COMMIT_SHA) \
		REPO_INFO=$(REPO_INFO) \
		TAG=$(TAG) \
		build/build.sh

.PHONY: build-native
build-native: ## Build controller binaries using host Go and its caches (Linux targets).
	bash build/build.sh

.PHONY: clean
clean: ## Remove .gocache directory.
	rm -rf bin/ .gocache/ .cache/

.PHONY: verify-docs
verify-docs: ## Verify doc generation
	hack/verify-annotation-docs.sh

.PHONY: static-check
static-check: ## Run verification script for boilerplate, codegen, gofmt, golint, lualint and chart-lint.
	@build/run-in-docker.sh \
	    MAC_OS=$(MAC_OS) \
		hack/verify-all.sh

.PHONY: golint-check
golint-check:
	@build/run-in-docker.sh \
	    MAC_OS=$(MAC_OS) \
		hack/verify-golint.sh

###############################
# Tests for ingress-nginx
###############################

.PHONY: test
test:  ## Run go unit tests.
	@E2E_IMAGE=$(GO_BUILD_IMAGE) USE_SHELL=/bin/sh build/run-in-docker.sh \
		PKG=$(PKG) \
		MAC_OS=$(MAC_OS) \
		ARCH=$(ARCH) \
		COMMIT_SHA=$(COMMIT_SHA) \
		REPO_INFO=$(REPO_INFO) \
		TAG=$(TAG) \
		GOFLAGS="-buildvcs=false" \
		test/test.sh

.PHONY: helm-test
helm-test: ## Run helm unit tests.
	helm unittest charts/ingress-nginx --file "tests/**/*_test.yaml"

.PHONY: lua-test
lua-test: ## Run lua unit tests.
	@build/run-in-docker.sh \
		MAC_OS=$(MAC_OS) \
		test/test-lua.sh

.PHONY: e2e-test
e2e-test:  ## Run e2e tests (expects access to a working Kubernetes cluster).
	@test/e2e/run-e2e-suite.sh

.PHONY: kind-e2e-test
kind-e2e-test:  ## Run e2e tests using kind.
	@test/e2e/run-kind-e2e.sh

.PHONY: kind-e2e-chart-tests
kind-e2e-chart-tests: ## Run helm chart e2e tests
	@test/e2e/run-chart-test.sh

.PHONY: e2e-test-binary
e2e-test-binary:  ## Build the Linux test binary and matching Ginkgo CLI from go.mod.
	CGO_ENABLED=0 GOOS=linux GOARCH=$(ARCH) go test -c -vet=off -trimpath -buildvcs=false -o test/e2e/e2e.test ./test/e2e
	CGO_ENABLED=0 GOOS=linux GOARCH=$(ARCH) go build -mod=mod -trimpath -buildvcs=false -o test/e2e-image/ginkgo github.com/onsi/ginkgo/v2/ginkgo

.PHONY: e2e-certgen-image
e2e-certgen-image: ## Build the webhook image from this checkout for local tests (never push).
	docker buildx build --platform linux/$(ARCH) --load --pull \
		$(CERTGEN_CACHE_FLAGS) \
		--build-arg GOLANG_VERSION=$(GO_VERSION) \
		--tag "$(CERTGEN_IMAGE)" images/kube-webhook-certgen/rootfs

.PHONY: print-e2e-suite
print-e2e-suite: e2e-test-binary ## Prints information about the suite of e2e tests.
	@build/run-in-docker.sh \
		MAC_OS=$(MAC_OS) \
		hack/print-e2e-suite.sh

.PHONY: vet
vet:
	@go vet $(shell go list ${PKG}/internal/... | grep -v vendor)

.PHONY: check_dead_links
check_dead_links: ## Check if the documentation contains dead links.
	@docker run ${PLATFORM_FLAG} ${PLATFORM} -t \
	  -w /tmp \
	  -v $$PWD:/tmp dkhamsing/awesome_bot:1.20.0 \
	  --allow-dupe \
	  --allow-redirect $(shell find $$PWD -mindepth 1 -name vendor -prune -o -name .modcache -prune -o -iname Changelog.md -prune -o -name "*.md" | sed -e "s#$$PWD/##")

.PHONY: dev-env
dev-env:  ## Starts a local Kubernetes cluster using kind, building and deploying the ingress controller.
	@build/dev-env.sh

.PHONY: dev-env-stop
dev-env-stop: ## Deletes local Kubernetes cluster created by kind.
	@kind delete cluster --name ingress-nginx-dev



.PHONY: live-docs
live-docs: ## Build and launch a local copy of the documentation website in http://localhost:8000
	@docker build ${PLATFORM_FLAG} ${PLATFORM} \
                  		--no-cache \
                  		 -t ingress-nginx-docs .github/actions/mkdocs
	@docker run ${PLATFORM_FLAG} ${PLATFORM} --rm -it \
		-p 8000:8000 \
		-v ${PWD}:/docs \
		--entrypoint /bin/bash   \
		ingress-nginx-docs \
		-c "pip install -r /docs/docs/requirements.txt && mkdocs serve --dev-addr=0.0.0.0:8000"

.PHONY: misspell
misspell:  ## Check for spelling errors.
	@go install github.com/client9/misspell/cmd/misspell@latest
	misspell \
		-locale US \
		-error \
		cmd/* internal/* deploy/* docs/* design/* test/* README.md

.PHONY: run-ingress-controller
run-ingress-controller: ## Run the ingress controller locally using a kubectl proxy connection.
	@build/run-ingress-controller.sh

.PHONY: builder
builder:
	docker buildx create --name $(BUILDER) --bootstrap --use || :
	docker buildx inspect $(BUILDER)

.PHONY: show-go-build-image
show-go-build-image:
	@printf '%s\n' "$(GO_BUILD_IMAGE)"

.PHONY: show-version
show-version:
	echo -n $(TAG)

BUILDER ?= ingress-nginx
PLATFORMS ?= amd64 arm64
BUILDX_PLATFORMS ?= linux/amd64,linux/arm64
PUBLISH_CONTROLLER ?= true
PUBLISH_CONTROLLER_CHROOT ?= true

.PHONY: release # Build a multi-arch docker image
release: builder
	echo "Building binaries..."
	$(foreach arch,$(PLATFORMS),$(MAKE) ARCH=$(arch) $(RELEASE_BUILD_TARGET);)

ifneq ($(PUBLISH_CONTROLLER),false)
	echo "Building and pushing ingress-nginx image...$(BUILDX_PLATFORMS)"

	docker buildx build \
		--no-cache \
		$(MAC_DOCKER_FLAGS) \
		--push \
		--pull \
		--progress plain \
		--platform $(BUILDX_PLATFORMS) \
		--build-arg BASE_IMAGE="$(BASE_IMAGE)" \
		--build-arg VERSION="$(TAG)" \
		--build-arg COMMIT_SHA="$(COMMIT_SHA)" \
		--build-arg BUILD_ID="$(BUILD_ID)" \
		-t $(REGISTRY)/controller:$(TAG) rootfs
endif

ifneq ($(PUBLISH_CONTROLLER_CHROOT),false)
	docker buildx build \
		--no-cache \
		$(MAC_DOCKER_FLAGS) \
		--push \
		--pull \
		--progress plain \
		--platform $(BUILDX_PLATFORMS)  \
		--build-arg BASE_IMAGE="$(BASE_IMAGE)" \
		--build-arg VERSION="$(TAG)" \
		--build-arg COMMIT_SHA="$(COMMIT_SHA)" \
		--build-arg BUILD_ID="$(BUILD_ID)" \
		-t $(REGISTRY)/controller-chroot:$(TAG) rootfs -f rootfs/Dockerfile-chroot
endif

.PHONY: build-docs
build-docs:
	pip install -r docs/requirements.txt
	mkdocs build --config-file mkdocs.yml

.PHONY: update-version
update-version: ## Update version in all relevant files
	@VERSION=$$(cat TAG | sed 's/^v//'); \
	echo "Updating version to $$VERSION..."; \
	sed -i -E "s/^(appVersion: ).*/\1$$VERSION/" charts/ingress-nginx/Chart.yaml; \
	sed -i -E "s/^(version: ).*/\1$$VERSION/" charts/ingress-nginx/Chart.yaml; \
	sed -i -E 's|^(\s+tag: ")[0-9]{4}\.[0-9]{1,2}\.[0-9]{1,2}(-[0-9]+)?(")|\1'"$$VERSION"'\3|' charts/ingress-nginx/values.yaml; \
	sed -i -E 's|^(\s+tag: )[0-9]{4}\.[0-9]{1,2}\.[0-9]{1,2}(-[0-9]+)?$$|\1'"$$VERSION"'|' charts/ingress-nginx/values.yaml; \
	echo "Version updated to $$VERSION in TAG, Chart.yaml, values.yaml"

.PHONY: update-changelog
update-changelog: ## Update CHANGELOG with git-cliff
	@VERSION=$$(cat TAG); \
	PREV_TAG=$$(git tag --sort=-creatordate | head -1); \
	echo "Updating CHANGELOG for $$VERSION (previous: $$PREV_TAG)..."; \
	git-cliff --config cliff.toml --tag "$$VERSION" "$$PREV_TAG..HEAD" --unreleased --prepend CHANGELOG.md
