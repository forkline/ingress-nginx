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

for arch in x86_64 aarch64; do
  export MOCK_MACHINE="$arch"
  expected=amd64
  if [[ "$arch" == aarch64 ]]; then
    expected=arm64
  fi
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n image | grep -- "--platform linux/$expected" >/dev/null
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n kind-e2e-chart-tests >/dev/null
  env -u ARCH make --no-print-directory -s -C "$ROOT" -n kind-e2e-test >/dev/null
done
make --no-print-directory -s -C "$ROOT" ARCH=amd64 -n image | grep -- '--platform linux/amd64' >/dev/null
test "$(make --no-print-directory -s -C "$ROOT" ARCH=amd64 show-go-build-image)" = "golang:$(cat "$ROOT/GOLANG_VERSION")-alpine"
if [[ -e "$GO_CALL_LOG" ]]; then
  echo "Make unexpectedly invoked Go:" >&2
  cat "$GO_CALL_LOG" >&2
  exit 1
fi
echo "Make architecture regression checks passed"
