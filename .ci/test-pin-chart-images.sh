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
