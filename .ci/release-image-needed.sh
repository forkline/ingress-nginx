#!/usr/bin/env bash
set -euo pipefail

# Only a confirmed missing manifest permits a release image push. Do not
# overwrite existing tags on a retry or treat authentication/network errors
# as missing tags.
if output=$(docker buildx imagetools inspect "$1" 2>&1); then
  echo false
elif grep -Eiq 'manifest unknown|name unknown|(^|: )[^ ]+: not found$|404 Not Found' <<< "$output"; then
  echo true
else
  printf '%s\n' "$output" >&2
  exit 1
fi
