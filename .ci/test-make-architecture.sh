#!/usr/bin/env bash
# Image-only targets must not invoke Go, even if an old toolchain is installed.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export GO_CALL_LOG="$TMP/go-called"
export PATH="$TMP:$PATH"
cat > "$TMP/go" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GO_CALL_LOG"
exit 1
EOF
cat > "$TMP/uname" <<'EOF'
#!/usr/bin/env bash
echo "$MOCK_MACHINE"
EOF
chmod +x "$TMP/go" "$TMP/uname"

# Ignore ambient architecture/platform overrides when exercising auto-detection.
unset ARCH PLATFORM
for pair in x86_64:amd64 aarch64:arm64 i686:386 armv7l:arm riscv64gc:riscv64 ppc64le:ppc64le; do
  export MOCK_MACHINE="${pair%:*}"
  expected="${pair#*:}"
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n image | grep -- "--platform linux/$expected" >/dev/null
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n kind-e2e-chart-tests >/dev/null
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n kind-e2e-test >/dev/null
done
make --no-print-directory -s -C "$ROOT" ARCH=amd64 -n image | grep -- '--platform linux/amd64' >/dev/null
test "$(make --no-print-directory -s -C "$ROOT" ARCH=amd64 show-go-build-image)" = "golang:$(cat "$ROOT/GOLANG_VERSION")-alpine"
# A dry-run must invoke the shared build target for both release architectures.
release_plan=$(make --no-print-directory -s -C "$ROOT" -n release PLATFORMS='amd64 arm64' RELEASE_BUILD_TARGET=build-native)
for arch in amd64 arm64; do
  grep -F -- "ARCH=$arch build-native" <<< "$release_plan" >/dev/null
done
if [[ -e "$GO_CALL_LOG" ]]; then
  echo "Make unexpectedly invoked Go:" >&2
  cat "$GO_CALL_LOG" >&2
  exit 1
fi
echo "Make architecture and release dry-run checks passed"
