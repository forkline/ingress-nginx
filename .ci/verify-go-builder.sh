#!/usr/bin/env bash
# Validate the actual local builder tag without downloading any image layers.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
image=$(make --no-print-directory -s -C "$ROOT" ARCH=amd64 show-go-build-image)
echo "Checking Go builder image: $image"
# A slow registry must not consume the entire E2E or release build budget.
# Retry once for transient errors, but fail closed rather than accept a missing tag.
for attempt in 1 2; do
  if timeout --kill-after=5s 45s docker buildx imagetools inspect "$image" >/dev/null; then
    exit 0
  fi
  echo "Go builder manifest check failed (attempt $attempt/2)" >&2
done
echo "::error::Could not verify Go builder image $image" >&2
exit 1
