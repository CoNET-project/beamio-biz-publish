#!/usr/bin/env bash
# Biz publish step 1: read-only precheck before the build, and again before the switch.
# APP_DIR default /var/www/biz.beamio.app/biz is a server directory name, not a hostname.
# Toolchain pins are the literal UNSET until a later order fills the measured values.
# Usage (after the pins are set):
#   1-server-precheck.sh --record FILE --record-sha256 HEX --phase pre
#   1-server-precheck.sh --record FILE --record-sha256 HEX --phase post --release-dir DIR
set -euo pipefail
export LC_ALL=C
umask 022

NODE_PIN=UNSET
YARN_PIN=UNSET
TOOL_PATH_PIN=UNSET
APP_DIR="/var/www/biz.beamio.app/biz"
REPO_URL="https://github.com/CoNET-project/SilentPassUI.git"
BRANCH="cashtrees"
KNOWN_BASE_VERSION="0.55.340"
KNOWN_BASE_COMMIT="e2caa8dc2b3fe47abfcb3f5cdc1755d5269853e3"
KNOWN_BASE_INDEX_SHA="18eb0536a91dcf5d71c18bf67e7b8817e1faa13cda783786e0503a2dd74a6a79"
KNOWN_BASE_MAIN="main.a0b1bfbb.js"
KNOWN_BASE_MAIN_SHA="6b73ed39d1cf0b94ae22f5bd5548df9ccf4481cb9656d429af614c86437e536a"
KNOWN_BASE_MANIFEST_SHA="e0bbf611213a994a8c296f54c723fc607ef3d49bf3067b83a5e4bc9c57a28778"
KNOWN_BASE_COUNT="94"

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }
owner_pair() { if stat -c '%u' "$1" >/dev/null 2>&1; then stat -c '%u:%g' "$1"; else stat -f '%u:%g' "$1"; fi; }
require_pin() {
  local name="$1" value="$2"
  if [ "$value" = "UNSET" ] || [ -z "$value" ]; then
    echo "pin not set: $name" >&2
    exit 1
  fi
}
check_ops_conf() {
  local f="${HOME}/.config/beamio-biz-publish/ops.conf" mode
  [ -e "$f" ] || return 0
  [ ! -L "$f" ] || { echo "OPS-CONF-REJECTED" >&2; exit 1; }
  if stat -c '%a' "$f" >/dev/null 2>&1; then mode="$(stat -c '%a' "$f")"; else mode="$(stat -f '%OLp' "$f")"; fi
  [ "$mode" = "600" ] || { echo "OPS-CONF-REJECTED" >&2; exit 1; }
  [ "$(owner_pair "$f")" = "$(id -u):$(id -g)" ] || { echo "OPS-CONF-REJECTED" >&2; exit 1; }
}

require_pin NODE_PIN "$NODE_PIN"
require_pin YARN_PIN "$YARN_PIN"
require_pin TOOL_PATH_PIN "$TOOL_PATH_PIN"

# ---- CB BEGIN shared publish-record block (byte-identical across the five scripts) ----
REC_KEYS="VERSION COMMIT TREE PARENT BASE_VERSION BASE_COMMIT10 BASE_MAIN BASE_MANIFEST_SHA BASE_INDEX_SHA BASE_PUBLISH_COUNT MANIFEST_SHA PUBLISH_COUNT YARN_LOCK_SHA NEW_MAIN NEW_MAIN_SHA NEW_INDEX_SHA"
usage_fail() { echo "USAGE-ERROR: $*" >&2; exit 2; }
load_record() { # arg: record file. KEY=VALUE lines; whitelist keys exactly once; typed values; reject shell metacharacters; never source the file
  local f="$1" k v tab REC_TSV
  [ -n "$f" ] && [ -f "$f" ] && [ ! -L "$f" ] || usage_fail "record missing or a symlink: ${f:-<empty>}"
  if ! REC_TSV="$(awk -v keys="$REC_KEYS" '
    BEGIN { n = split(keys, K, " "); for (i = 1; i <= n; i++) allowed[K[i]] = 1 }
    /^[A-Z][A-Z0-9_]*=[^ \t]+$/ {
      k = $0; sub(/=.*$/, "", k); v = $0; sub(/^[^=]*=/, "", v)
      if (!(k in allowed)) { print "unknown key: " k > "/dev/stderr"; bad = 1; next }
      if (k in seen) { print "duplicate key: " k > "/dev/stderr"; bad = 1; next }
      if (v ~ /[$`;|&<>]/) { print "record value rejected: " k > "/dev/stderr"; bad = 1; next }
      seen[k] = 1; print k "\t" v; next
    }
    { print "malformed record line " NR > "/dev/stderr"; bad = 1 }
    END {
      for (i = 1; i <= n; i++) if (!(K[i] in seen)) { print "missing key: " K[i] > "/dev/stderr"; bad = 1 }
      exit bad + 0
    }' "$f")"; then usage_fail "record invalid: $f"; fi
  tab="$(printf '\t')"
  while IFS="$tab" read -r k v; do
    case "$k" in
      VERSION) VERSION="$v" ;;
      COMMIT) COMMIT="$v" ;;
      TREE) TREE="$v" ;;
      PARENT) PARENT="$v" ;;
      BASE_VERSION) BASE_VERSION="$v" ;;
      BASE_COMMIT10) BASE_COMMIT10="$v" ;;
      BASE_MAIN) BASE_MAIN="$v" ;;
      BASE_MANIFEST_SHA) BASE_MANIFEST_SHA="$v" ;;
      BASE_INDEX_SHA) BASE_INDEX_SHA="$v" ;;
      BASE_PUBLISH_COUNT) BASE_PUBLISH_COUNT="$v" ;;
      MANIFEST_SHA) MANIFEST_SHA="$v" ;;
      PUBLISH_COUNT) PUBLISH_COUNT="$v" ;;
      YARN_LOCK_SHA) YARN_LOCK_SHA="$v" ;;
      NEW_MAIN) NEW_MAIN="$v" ;;
      NEW_MAIN_SHA) NEW_MAIN_SHA="$v" ;;
      NEW_INDEX_SHA) NEW_INDEX_SHA="$v" ;;
      *) usage_fail "internal: unmapped key $k" ;;
    esac
  done <<EOF
$REC_TSV
EOF
  chk() { printf '%s' "$2" | grep -Eq -- "$3" || usage_fail "record value has wrong format: $1"; }
  chk VERSION "$VERSION" '^[0-9]+\.[0-9]+\.[0-9]+$'
  chk BASE_VERSION "$BASE_VERSION" '^[0-9]+\.[0-9]+\.[0-9]+$'
  chk COMMIT "$COMMIT" '^[0-9a-f]{40}$'
  chk TREE "$TREE" '^[0-9a-f]{40}$'
  chk PARENT "$PARENT" '^[0-9a-f]{40}$'
  chk BASE_COMMIT10 "$BASE_COMMIT10" '^[0-9a-f]{10}$'
  chk BASE_MAIN "$BASE_MAIN" '^main\.[0-9a-f]{8}\.js$'
  chk NEW_MAIN "$NEW_MAIN" '^main\.[0-9a-f]{8}\.js$'
  chk BASE_PUBLISH_COUNT "$BASE_PUBLISH_COUNT" '^[1-9][0-9]*$'
  chk PUBLISH_COUNT "$PUBLISH_COUNT" '^[1-9][0-9]*$'
  chk BASE_MANIFEST_SHA "$BASE_MANIFEST_SHA" '^[0-9a-f]{64}$'
  chk BASE_INDEX_SHA "$BASE_INDEX_SHA" '^[0-9a-f]{64}$'
  chk MANIFEST_SHA "$MANIFEST_SHA" '^[0-9a-f]{64}$'
  chk YARN_LOCK_SHA "$YARN_LOCK_SHA" '^[0-9a-f]{64}$'
  chk NEW_MAIN_SHA "$NEW_MAIN_SHA" '^[0-9a-f]{64}$'
  chk NEW_INDEX_SHA "$NEW_INDEX_SHA" '^[0-9a-f]{64}$'
}
# ---- CB END shared publish-record block ----

RECORD_FILE=""
RECORD_SHA=""
PHASE=""
RELEASE_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD_FILE="${2:-}"; shift 2 ;;
    --record-sha256) RECORD_SHA="${2:-}"; shift 2 ;;
    --phase) PHASE="${2:-}"; shift 2 ;;
    --release-dir) RELEASE_DIR="${2:-}"; shift 2 ;;
    --app-dir) APP_DIR="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done
[ "$PHASE" = "pre" ] || [ "$PHASE" = "post" ] || usage_fail "--phase pre or post is required"
[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
check_ops_conf
case "$TOOL_PATH_PIN" in
  /*) export PATH="${TOOL_PATH_PIN}:${PATH}" ;;
  *) echo "pin not set: TOOL_PATH_PIN" >&2; exit 1 ;;
esac
[ "$(node -v)" = "$NODE_PIN" ] || { echo "NODE-PIN-MISMATCH" >&2; exit 1; }
[ "$(yarn -v)" = "$YARN_PIN" ] || { echo "YARN-PIN-MISMATCH" >&2; exit 1; }
printf '%s' "$RECORD_SHA" | grep -Eq '^[0-9a-f]{64}$' || usage_fail "record sha256 has wrong format"
REC_COPY="$(mktemp)"
trap 'rm -f "$REC_COPY"' EXIT
cp "$RECORD_FILE" "$REC_COPY"
chmod 600 "$REC_COPY"
[ "$(hash_file "$REC_COPY")" = "$RECORD_SHA" ] || { echo "RECORD-SHA-MISMATCH" >&2; exit 1; }
load_record "$REC_COPY"
[ "$BASE_VERSION" = "$KNOWN_BASE_VERSION" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
[ "$BASE_COMMIT10" = "$(printf '%s' "$KNOWN_BASE_COMMIT" | cut -c1-10)" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
[ "$BASE_MAIN" = "$KNOWN_BASE_MAIN" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
[ "$BASE_INDEX_SHA" = "$KNOWN_BASE_INDEX_SHA" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
[ "$BASE_MANIFEST_SHA" = "$KNOWN_BASE_MANIFEST_SHA" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
[ "$BASE_PUBLISH_COUNT" = "$KNOWN_BASE_COUNT" ] || { echo "BASELINE-PIN-MISMATCH" >&2; exit 1; }
remote="$(git ls-remote "$REPO_URL" "refs/heads/$BRANCH")"
[ "$(printf '%s' "$remote" | awk '{print $1}')" = "$COMMIT" ] || { echo "REMOTE-HEAD-MISMATCH" >&2; exit 1; }
if [ "$PHASE" = "pre" ]; then
  [ -f "$APP_DIR/index.html" ] || { echo "LIVE-INDEX-MISSING" >&2; exit 1; }
  [ "$(hash_file "$APP_DIR/index.html")" = "$KNOWN_BASE_INDEX_SHA" ] || { echo "LIVE-INDEX-MISMATCH" >&2; exit 1; }
  [ "$(hash_file "$APP_DIR/static/js/$KNOWN_BASE_MAIN")" = "$KNOWN_BASE_MAIN_SHA" ] || { echo "LIVE-MAIN-MISMATCH" >&2; exit 1; }
  [ ! -e "$APP_DIR/update.json" ] || { echo "OTA-PRESENT" >&2; exit 1; }
  echo "PRECHECK-OK phase=pre"
else
  [ -n "$RELEASE_DIR" ] || usage_fail "post phase requires --release-dir"
  [ "$(hash_file "$RELEASE_DIR/web-files.sha256")" = "$MANIFEST_SHA" ] || { echo "RELEASE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }
  echo "PRECHECK-OK phase=post"
fi
