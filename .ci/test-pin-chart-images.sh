#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -R "$root/charts/ingress-nginx" "$tmp/chart"
mkdir "$tmp/bin"
export PATH="$tmp/bin:$PATH"

cat > "$tmp/bin/docker" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1 $2 $3" == "buildx imagetools inspect" ]]
if [[ "$4" == --raw ]]; then
  if [[ -n "${BAD_PLATFORM:-}" ]]; then
    echo '{"schemaVersion":2,"manifests":[{"platform":{"os":"linux","architecture":"amd64"}}]}'
  else
    echo '{"schemaVersion":2,"manifests":[{"platform":{"os":"linux","architecture":"amd64"}},{"platform":{"os":"linux","architecture":"arm64"}}]}'
  fi
  exit
fi
if [[ -n "${REGISTRY_ERROR:-}" ]]; then
  echo "$REGISTRY_ERROR" >&2
  exit 1
fi
case "$4" in
  */controller:*) char=a ;;
  */controller-chroot:*) char=b ;;
  */kube-webhook-certgen:*) char=c ;;
  */defaultbackend-amd64:*) char=d ;;
  *) exit 1 ;;
esac
printf 'Digest: sha256:%s\n' "$(printf '%064d' 0 | tr 0 "$char")"
MOCK
chmod +x "$tmp/bin/docker"

# Verify the real Makefile parses and selects the correct release targets.
# Dry runs use an empty PLATFORMS list so no recursive build is invoked.
release_plan() {
  make -s -n -C "$root" release ARCH=amd64 PLATFORMS= TAG=test \
    REGISTRY=example.invalid/release BASE_IMAGE=example.invalid/base:test \
    PUBLISH_CONTROLLER="$1" PUBLISH_CONTROLLER_CHROOT="$2"
}
assert_release_plan() {
  local plan=$1 controller=$2 chroot=$3
  local controller_count chroot_count
  controller_count=$(grep -Fc -- '-t example.invalid/release/controller:test rootfs' <<< "$plan" || true)
  chroot_count=$(grep -Fc -- '-t example.invalid/release/controller-chroot:test rootfs' <<< "$plan" || true)
  [[ "$controller_count" == "$controller" && "$chroot_count" == "$chroot" ]]
}
assert_release_plan "$(release_plan true true)" 1 1
assert_release_plan "$(release_plan true false)" 1 0
assert_release_plan "$(release_plan false true)" 0 1
assert_release_plan "$(release_plan false false)" 0 0

# Local build targets must remain available regardless of release flags.
for target in image image-chroot; do
  make -s -n -C "$root" "$target" ARCH=amd64 TAG=test \
    REGISTRY=example.invalid/release BASE_IMAGE=example.invalid/base:test \
    PUBLISH_CONTROLLER=false PUBLISH_CONTROLLER_CHROOT=false > "$tmp/$target"
done
grep -F -- '-t example.invalid/release/controller:test rootfs' "$tmp/image"
grep -F -- '-t example.invalid/release/controller-chroot:test rootfs' "$tmp/image-chroot"

# Exercise the actual release version-bump target on a disposable copy.
mkdir -p "$tmp/version/charts/ingress-nginx"
cp "$root/Makefile" "$tmp/version/"
cp "$tmp/chart/Chart.yaml" "$tmp/chart/values.yaml" "$tmp/version/charts/ingress-nginx/"
printf 'v2099.12.31-2\n' > "$tmp/version/TAG"
make -s -C "$tmp/version" update-version ARCH=amd64 \
  REPO_INFO=test COMMIT_SHA=test GO_VERSION=test BASE_IMAGE=example.invalid/base:test
bumped="$tmp/version/charts/ingress-nginx"
[[ "$(yq -r '.version' "$bumped/Chart.yaml")" == 2099.12.31-2 ]]
[[ "$(yq -r '.appVersion' "$bumped/Chart.yaml")" == 2099.12.31-2 ]]
[[ "$(yq -r '.controller.image.tag' "$bumped/values.yaml")" == 2099.12.31-2 ]]
[[ "$(yq -r '.controller.admissionWebhooks.patch.image.tag' "$bumped/values.yaml")" == 2099.12.31-2 ]]
[[ "$(yq -r '.defaultBackend.image.tag' "$bumped/values.yaml")" == 1.5 ]]

version=$(yq -r '.version' "$tmp/chart/Chart.yaml")
original="$tmp/chart/values.yaml"
cp "$original" "$tmp/original.yaml"

if BAD_PLATFORM=1 bash "$root/.ci/pin-chart-images.sh" "$tmp/chart" "$version"; then
  echo "Expected missing arm64 to fail" >&2
  exit 1
fi
cmp "$original" "$tmp/original.yaml"
if bash "$root/.ci/pin-chart-images.sh" "$tmp/chart" wrong-version; then
  echo "Expected version mismatch to fail" >&2
  exit 1
fi
cmp "$original" "$tmp/original.yaml"

bash "$root/.ci/pin-chart-images.sh" "$tmp/chart" "$version"
a=$(printf '%064d' 0 | tr 0 a)
b=$(printf '%064d' 0 | tr 0 b)
c=$(printf '%064d' 0 | tr 0 c)
d=$(printf '%064d' 0 | tr 0 d)
helm template test "$tmp/chart" --set defaultBackend.enabled=true > "$tmp/rendered"
grep -F "ghcr.io/forkline/ingress-nginx/controller:$version@sha256:$a" "$tmp/rendered"
grep -F "ghcr.io/forkline/ingress-nginx/kube-webhook-certgen:$version@sha256:$c" "$tmp/rendered"
grep -F "registry.k8s.io/defaultbackend-amd64:1.5@sha256:$d" "$tmp/rendered"
helm template test "$tmp/chart" --set controller.kind=DaemonSet --set controller.image.chroot=true > "$tmp/chroot"
grep -F "ghcr.io/forkline/ingress-nginx/controller-chroot:$version@sha256:$b" "$tmp/chroot"
helm template test "$tmp/chart" --set-string controller.image.tag=custom \
  --set-string controller.image.digest= > "$tmp/custom"
grep -F "ghcr.io/forkline/ingress-nginx/controller:custom" "$tmp/custom"
if grep -F "controller:custom@" "$tmp/custom"; then
  echo "An explicitly cleared digest must not be used" >&2
  exit 1
fi

[[ "$(bash "$root/.ci/release-image-needed.sh" ghcr.io/forkline/ingress-nginx/controller:test)" == false ]]
[[ "$(REGISTRY_ERROR='manifest unknown' bash "$root/.ci/release-image-needed.sh" image:test)" == true ]]
if REGISTRY_ERROR='unauthorized' bash "$root/.ci/release-image-needed.sh" image:test; then
  echo "Expected registry authentication failure to fail closed" >&2
  exit 1
fi
echo "Digest pinning tests passed"
