#!/usr/bin/env bash
# Regression coverage for local and registry-only images, without Docker or Kind.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export LOG="$TMP/log" STATE="$TMP/state"
export PATH="$TMP:$PATH"
cat > "$TMP/kubectl" <<'EOF'
#!/usr/bin/env bash
echo arm64
EOF
cat > "$TMP/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$LOG"
case "$1 $2" in
  'image save')
    [[ -e "$STATE" ]] || exit 1
    ;;
  'pull --platform')
    [[ "${FAIL_PULL:-false}" != true ]] || exit 1
    touch "$STATE"
    ;;
  *) exit 99 ;;
esac
EOF
cat > "$TMP/kind" <<'EOF'
#!/usr/bin/env bash
echo "kind $*" >> "$LOG"
EOF
chmod +x "$TMP/kubectl" "$TMP/docker" "$TMP/kind"
run() {
  bash "$ROOT/test/e2e/load-kind-image.sh" example/nginx:1 test-cluster worker1,worker2
}
touch "$STATE"
run
if grep -q '^pull ' "$LOG"; then
  echo "Unexpected registry pull for a locally available image" >&2
  exit 1
fi
grep -q '^image save --platform linux/arm64 ' "$LOG"
grep -q '^kind load image-archive --name=test-cluster --nodes=worker1,worker2 ' "$LOG"
rm "$STATE"
: > "$LOG"
run
grep -qx 'pull --platform linux/arm64 example/nginx:1' "$LOG"
[[ $(grep -c '^image save ' "$LOG") == 2 ]]
grep -q '^kind load image-archive ' "$LOG"
rm "$STATE"
: > "$LOG"
if FAIL_PULL=true run; then
  echo "Expected a failed pull to abort loading" >&2
  exit 1
fi
if grep -q '^kind ' "$LOG"; then
  echo "Unexpected Kind import after failed pull" >&2
  exit 1
fi
echo "Kind image loader regression checks passed"
