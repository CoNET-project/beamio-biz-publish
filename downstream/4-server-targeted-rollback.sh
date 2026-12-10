#!/usr/bin/env bash
# Biz publish step 4: put back only the files listed in a backup's changed.list.
# Files the release added are left in place. index.html is restored last.
# APP_DIR default /var/www/biz.beamio.app/biz is a server directory name, not a hostname.
# Usage:
#   4-server-targeted-rollback.sh --record FILE --record-sha256 HEX --backup-id ID --confirm ID
# Optional stand-ins: --app-dir DIR --backup-root DIR
set -euo pipefail
export LC_ALL=C
umask 022

APP_DIR="/var/www/biz.beamio.app/biz"
BACKUP_ROOT="${HOME}/biz-backups"
RECORD_FILE=""
RECORD_SHA=""
BACKUP_ID=""
CONFIRM=""

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }
mode_of() { if stat -c '%a' "$1" >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%OLp' "$1"; fi; }
owner_pair() { if stat -c '%u' "$1" >/dev/null 2>&1; then stat -c '%u:%g' "$1"; else stat -f '%u:%g' "$1"; fi; }

# ---- CB BEGIN shared publish-record block (byte-identical across the six scripts) ----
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

while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD_FILE="${2:-}"; shift 2 ;;
    --record-sha256) RECORD_SHA="${2:-}"; shift 2 ;;
    --backup-id) BACKUP_ID="${2:-}"; shift 2 ;;
    --confirm) CONFIRM="${2:-}"; shift 2 ;;
    --app-dir) APP_DIR="${2:-}"; shift 2 ;;
    --backup-root) BACKUP_ROOT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
[ -n "$BACKUP_ID" ] || usage_fail "--backup-id is required"
[ -n "$CONFIRM" ] || usage_fail "rollback requires --confirm <backup-id>"
[ "$CONFIRM" = "$BACKUP_ID" ] || usage_fail "--confirm does not match --backup-id"
printf '%s' "$RECORD_SHA" | grep -Eq '^[0-9a-f]{64}$' || usage_fail "record sha256 has wrong format"
REC_COPY="$(mktemp)"
trap 'rm -f "$REC_COPY"' EXIT
cp "$RECORD_FILE" "$REC_COPY"
chmod 600 "$REC_COPY"
[ "$(hash_file "$REC_COPY")" = "$RECORD_SHA" ] || { echo "RECORD-SHA-MISMATCH" >&2; exit 1; }
load_record "$REC_COPY"

COMMIT10="$(printf '%s' "$COMMIT" | cut -c1-10)"
ver_re="${VERSION//./[.]}"
BACKUP_RE="^biz-${ver_re}-${COMMIT10}-[0-9]{8}$"
printf '%s' "$BACKUP_ID" | grep -Eq -- "$BACKUP_RE" || usage_fail "backup id does not match biz-<version>-<commit10>-<yyyymmdd>"
case "$APP_DIR" in /*) ;; *) usage_fail "app dir must be absolute" ;; esac
DEST="$BACKUP_ROOT/$BACKUP_ID"
[ -d "$DEST/tree" ] && [ ! -L "$DEST" ] && [ ! -L "$DEST/tree" ] || usage_fail "backup tree missing"
[ -f "$DEST/changed.list" ] || usage_fail "changed.list missing"
[ "$(owner_pair "$APP_DIR")" = "$(id -u):$(id -g)" ] || usage_fail "app dir is not owned by the current user"

mkdir -p "$BACKUP_ROOT"
LOCK_DIR="$BACKUP_ROOT/.switch.lock.d"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  echo "LOCK BUSY" >&2
  exit 1
fi
cleanup_lock() { rm -f "$LOCK_DIR/pid"; rmdir "$LOCK_DIR" 2>/dev/null || true; }
trap 'rm -f "$REC_COPY"; cleanup_lock' EXIT
if [ -x /usr/bin/flock ]; then
  exec 9>"$LOCK_DIR/pid"
  /usr/bin/flock -n 9 || { echo "LOCK BUSY" >&2; exit 1; }
fi

: > "$DEST/rollback-order.txt"
restore_one() {
  local rel="$1" src dest tmp mode tmp_sha src_sha
  src="$DEST/tree/$rel"
  dest="$APP_DIR/$rel"
  [ -f "$src" ] && [ ! -L "$src" ] || { echo "BACKUP-FILE-MISSING" >&2; exit 1; }
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "${APP_DIR}/.beamio-rollback.XXXXXX")"
  if ! cp "$src" "$tmp"; then
    rm -f "$tmp"
    echo "ROLLBACK-STAGE-FAILED: $rel" >&2
    exit 1
  fi
  mode="$(mode_of "$src")"
  if ! chmod "$mode" "$tmp"; then
    rm -f "$tmp"
    echo "ROLLBACK-STAGE-FAILED: $rel" >&2
    exit 1
  fi
  if ! tmp_sha="$(hash_file "$tmp")" || ! src_sha="$(hash_file "$src")" || [ "$tmp_sha" != "$src_sha" ]; then
    rm -f "$tmp"
    echo "ROLLBACK-TEMP-HASH-MISMATCH: $rel" >&2
    exit 1
  fi
  mv -f "$tmp" "$dest"
  printf '%s\n' "$rel" >> "$DEST/rollback-order.txt"
}
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  case "$rel" in
    index.html) ;;
    *) restore_one "$rel" ;;
  esac
done < "$DEST/changed.list"
if grep -qx 'index.html' "$DEST/changed.list"; then
  restore_one "index.html"
fi
if [ -s "$DEST/rollback-order.txt" ] && grep -qx 'index.html' "$DEST/changed.list"; then
  [ "$(tail -n 1 "$DEST/rollback-order.txt")" = "index.html" ] || { echo "INDEX-NOT-LAST" >&2; exit 1; }
fi
echo "ROLLBACK-OK backup-id=$BACKUP_ID"
