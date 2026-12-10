#!/usr/bin/env bash
set -euo pipefail

chart=$1
version=$2
values="$chart/values.yaml"

if [[ "$(yq -r '.version' "$chart/Chart.yaml")" != "$version" ||
      "$(yq -r '.appVersion' "$chart/Chart.yaml")" != "$version" ]]; then
  echo "Chart version does not match release $version" >&2
  exit 1
fi

registry=$(yq -r '.global.image.registry' "$values")
controller=$(yq -r '.controller.image.image' "$values")
certgen=$(yq -r '.controller.admissionWebhooks.patch.image.image' "$values")
backend_registry=$(yq -r '.defaultBackend.image.registry' "$values")
backend=$(yq -r '.defaultBackend.image.image' "$values")
backend_tag=$(yq -r '.defaultBackend.image.tag' "$values")

if [[ "$(yq -r '.controller.image.tag' "$values")" != "$version" ||
      "$(yq -r '.controller.admissionWebhooks.patch.image.tag' "$values")" != "$version" ]]; then
  echo "Forkline image tags do not match release $version" >&2
  exit 1
fi

resolve_digest() {
  local repository=$1 tag=$2 multiarch=$3
  local info digest manifest

  info=$(docker buildx imagetools inspect "$repository:$tag") || return 1
  digest=$(awk '$1 == "Digest:" { print $2; exit }' <<< "$info")
  if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "Missing or invalid digest for $repository:$tag" >&2
    return 1
  fi

  # Verify the exact digest is available, not just the tag. Require both
  # release platforms in the index, ignoring attestations (unknown/unknown).
  manifest=$(docker buildx imagetools inspect --raw "$repository@$digest") || return 1
  if [[ "$multiarch" == true ]]; then
    jq -e '
      [.manifests[] | select(.platform.os == "linux") | .platform.architecture]
      | (index("amd64") != null) and (index("arm64") != null)
    ' <<< "$manifest" >/dev/null || return 1
  else
    jq -e '.schemaVersion == 2' <<< "$manifest" >/dev/null || return 1
  fi
  printf '%s\n' "$digest"
}

# Resolve all digests before mutating values; a missing image fails the release.
CONTROLLER_DIGEST=$(resolve_digest "$registry/$controller" "$version" true)
CHROOT_DIGEST=$(resolve_digest "$registry/$controller-chroot" "$version" true)
CERTGEN_DIGEST=$(resolve_digest "$registry/$certgen" "$version" true)
BACKEND_DIGEST=$(resolve_digest "$backend_registry/$backend" "$backend_tag" false)
export CONTROLLER_DIGEST CHROOT_DIGEST CERTGEN_DIGEST BACKEND_DIGEST

yq -i '
  .controller.image.digest = strenv(CONTROLLER_DIGEST) |
  .controller.image.digestChroot = strenv(CHROOT_DIGEST) |
  .controller.admissionWebhooks.patch.image.digest = strenv(CERTGEN_DIGEST) |
  .defaultBackend.image.digest = strenv(BACKEND_DIGEST)
' "$values"

echo "Pinned release image digests in $values"
