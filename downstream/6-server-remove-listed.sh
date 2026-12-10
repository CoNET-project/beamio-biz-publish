#!/usr/bin/env bash
# Biz publish step 6: back up and remove the 16 listed public residual/sourcemap files after switch.
# G1b 执行前，Peter 须在 Biz 页签直接确认这 16 个文件；未经该确认不得运行本脚本。
# APP_DIR default /var/www/biz.beamio.app/biz is a server directory name, not a hostname.
# Runs ONLY after a successful switch (SWITCH-RESULT.txt must have status=switched).
# Never uses rm -rf or wildcards; backs up each file under $HOME/biz-backups/<backup-id>/removed/ and verifies sha before removing.
# Usage:
#   6-server-remove-listed.sh --record FILE --record-sha256 HEX --confirm ID [--backup-id ID] [--baseline-manifest FILE] [--release-manifest FILE | --release-dir DIR] [--app-dir DIR] [--backup-root DIR] [--dry-run]
set -euo pipefail
export LC_ALL=C
umask 022

APP_DIR="/var/www/biz.beamio.app/biz"
BACKUP_ROOT="${HOME}/biz-backups"
BASELINE_MANIFEST="$HOME/biz-domain-ca-release-e2caa8dc/build.sha256"
KNOWN_BASE_MANIFEST_SHA="e0bbf611213a994a8c296f54c723fc607ef3d49bf3067b83a5e4bc9c57a28778"
KNOWN_BASE_COUNT="94"
RECORD_FILE=""
RECORD_SHA=""
CONFIRM=""
BACKUP_ID=""
RELEASE_MANIFEST=""
RELEASE_DIR=""
DRY_RUN=0

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }
owner_pair() { if stat -c '%u' "$1" >/dev/null 2>&1; then stat -c '%u:%g' "$1"; else stat -f '%u:%g' "$1"; fi; }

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

while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD_FILE="${2:-}"; shift 2 ;;
    --record-sha256) RECORD_SHA="${2:-}"; shift 2 ;;
    --confirm) CONFIRM="${2:-}"; shift 2 ;;
    --backup-id) BACKUP_ID="${2:-}"; shift 2 ;;
    --baseline-manifest) BASELINE_MANIFEST="${2:-}"; shift 2 ;;
    --release-manifest) RELEASE_MANIFEST="${2:-}"; shift 2 ;;
    --release-dir) RELEASE_DIR="${2:-}"; shift 2 ;;
    --app-dir) APP_DIR="${2:-}"; shift 2 ;;
    --backup-root) BACKUP_ROOT="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
[ -n "$CONFIRM" ] || usage_fail "removal requires --confirm <backup-id>"
if [ -n "$BACKUP_ID" ] && [ "$BACKUP_ID" != "$CONFIRM" ]; then
  usage_fail "--confirm does not match --backup-id"
fi
BACKUP_ID="$CONFIRM"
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
case "$BACKUP_ROOT" in /*) ;; *) usage_fail "backup root must be absolute" ;; esac
[ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || usage_fail "app dir missing or a symlink"
[ -d "$BACKUP_ROOT" ] && [ ! -L "$BACKUP_ROOT" ] || usage_fail "backup root missing or a symlink"
[ "$(owner_pair "$APP_DIR")" = "$(id -u):$(id -g)" ] || usage_fail "app dir is not owned by the current user"

DEST="$BACKUP_ROOT/$BACKUP_ID"
[ -d "$DEST" ] && [ ! -L "$DEST" ] || { echo "SWITCH-STATUS-MISSING: backup dir absent" >&2; exit 1; }
SWITCH_REC="$DEST/SWITCH-RESULT.txt"
[ -f "$SWITCH_REC" ] && [ ! -L "$SWITCH_REC" ] || { echo "SWITCH-STATUS-MISSING" >&2; exit 1; }
sw_status=""; sw_id=""; sw_rec_sha=""; sw_commit=""
while IFS= read -r line; do
  case "$line" in
    status=*) sw_status="${line#status=}" ;;
    backup_id=*) sw_id="${line#backup_id=}" ;;
    record_sha256=*) sw_rec_sha="${line#record_sha256=}" ;;
    commit=*) sw_commit="${line#commit=}" ;;
  esac
done < "$SWITCH_REC"
[ "$sw_status" = "switched" ] && [ "$sw_id" = "$BACKUP_ID" ] && [ "$sw_rec_sha" = "$RECORD_SHA" ] && [ "$sw_commit" = "$COMMIT" ] || {
  echo "SWITCH-STATUS-MISSING" >&2
  exit 1
}

[ -f "$BASELINE_MANIFEST" ] && [ ! -L "$BASELINE_MANIFEST" ] || { echo "BASELINE-MANIFEST-MISSING" >&2; exit 1; }
[ "$(hash_file "$BASELINE_MANIFEST")" = "$KNOWN_BASE_MANIFEST_SHA" ] || { echo "BASELINE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$BASELINE_MANIFEST")" = "$BASE_MANIFEST_SHA" ] || { echo "BASELINE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }

if [ -z "$RELEASE_MANIFEST" ]; then
  if [ -n "$RELEASE_DIR" ]; then
    RELEASE_MANIFEST="$RELEASE_DIR/web-files.sha256"
  else
    RELEASE_MANIFEST="$DEST/release-web-files.sha256"
  fi
fi
[ -f "$RELEASE_MANIFEST" ] && [ ! -L "$RELEASE_MANIFEST" ] || { echo "RELEASE-MANIFEST-MISSING" >&2; exit 1; }
[ "$(hash_file "$RELEASE_MANIFEST")" = "$MANIFEST_SHA" ] || { echo "RELEASE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }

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

python3 - "$APP_DIR" "$DEST" "$BASELINE_MANIFEST" "$KNOWN_BASE_COUNT" "$RELEASE_MANIFEST" "$PUBLISH_COUNT" "$DRY_RUN" <<'PY'
import hashlib, os, re, shutil, sys

app_dir, dest_dir, base_path, want_base_count, rel_path, want_rel_count, dry_str = sys.argv[1:8]
dry_run = dry_str == "1"
pat_rel = re.compile(r"^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$")
pat_base = re.compile(r"^[0-9a-f]{64}  (?:\./)?[A-Za-z0-9._/-]+$")

FIXED_7 = [
    ("static/js/741.36bb766d.chunk.js", "dba4a5fe50a501fcd97dbf989a84134f9549ac72d6ec80950f2714a9a1224b4e"),
    ("static/js/741.36bb766d.chunk.js.map", "16a03a5270c736431d9e2d2d5559c61766368251e81edd3d9daa152e2527e87a"),
    ("static/js/beamio-chat-gossip.ee5c484d.chunk.js", "55d806bf9eb78e4891b885d3eb1181c8f485df406188f71a2ecea66d2f3f438a"),
    ("static/js/beamio-chat-gossip.ee5c484d.chunk.js.map", "e7c5c8e98b8c2b4658b2e00ecec418e769b74e18b4f34f6e4cb237ef61448b0e"),
    ("static/js/main.9b9b50b6.js", "d42fbad38ba730aa2779423b57f9033b1529efc326466a5d3c2450e02cbdd020"),
    ("static/js/main.9b9b50b6.js.LICENSE.txt", "8c38a95eeb18062430d508c4548016405b077dad1df9042136501ac635ccfd2b"),
    ("static/js/main.9b9b50b6.js.map", "6b4206bb78c106f483bfa34fa3667e2a3963b5ace82f92c64cbc350b563368a7"),
]
BASE_MAPS_9 = [
    "static/css/main.88033484.css.map",
    "static/js/453.781ec70c.chunk.js.map",
    "static/js/726.0b778bf9.chunk.js.map",
    "static/js/741.d9d7c4ea.chunk.js.map",
    "static/js/749.625c6158.chunk.js.map",
    "static/js/798.b386445c.chunk.js.map",
    "static/js/833.f126019c.chunk.js.map",
    "static/js/beamio-chat-gossip.4e8b5188.chunk.js.map",
    "static/js/main.a0b1bfbb.js.map",
]

def load(path, is_base):
    rows = {}
    pat = pat_base if is_base else pat_rel
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw[:-1] if raw.endswith("\n") else raw
            if not line:
                continue
            if not pat.match(line):
                sys.stderr.write("MANIFEST-LINE-REJECTED\n")
                sys.exit(1)
            digest, name = line.split("  ", 1)
            if name.startswith("./"):
                name = name[2:]
            if name.startswith("/") or "/../" in ("/" + name + "/") or name in (".", "..") or name in rows:
                sys.stderr.write("MANIFEST-LINE-REJECTED\n")
                sys.exit(1)
            rows[name] = digest
    return rows

def file_sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def check_no_symlink_path(rel):
    cur = app_dir
    for part in rel.split("/"):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            sys.stderr.write("SYMLINK-REJECTED: " + rel + "\n")
            sys.exit(1)

base = load(base_path, True)
if str(len(base)) != want_base_count:
    sys.stderr.write("BASELINE-MANIFEST-COUNT-MISMATCH\n")
    sys.exit(1)
new_build = load(rel_path, False)
if str(len(new_build)) != want_rel_count:
    sys.stderr.write("RELEASE-COUNT-MISMATCH\n")
    sys.exit(1)

targets = list(FIXED_7)
for rel in BASE_MAPS_9:
    if rel not in base:
        sys.stderr.write("BASELINE-MAP-MISSING: " + rel + "\n")
        sys.exit(1)
    targets.append((rel, base[rel]))

actions = []
for rel, want_sha in targets:
    if rel in new_build:
        sys.stderr.write("IN-NEW-BUILD " + rel + "\n")
        sys.exit(1)
    check_no_symlink_path(rel)
    target = os.path.join(app_dir, rel)
    if not os.path.lexists(target):
        actions.append((rel, want_sha, "ALREADY-ABSENT"))
        continue
    if not os.path.isfile(target) or os.path.islink(target):
        sys.stderr.write("NOT-REGULAR-FILE " + rel + "\n")
        sys.exit(1)
    got_sha = file_sha(target)
    if got_sha != want_sha:
        sys.stderr.write("SHA-MISMATCH " + rel + "\n")
        sys.exit(1)
    actions.append((rel, want_sha, "REMOVE"))

if dry_run:
    for rel, want_sha, act in actions:
        if act == "ALREADY-ABSENT":
            print("PLAN ALREADY-ABSENT %s expected_sha=%s" % (rel, want_sha))
        else:
            bak = os.path.join(dest_dir, "removed", rel)
            print("PLAN REMOVE %s sha=%s backup=%s" % (rel, want_sha, bak))
    print("DRY-RUN-OK count=16")
    sys.exit(0)

removed_root = os.path.join(dest_dir, "removed")
record_path = os.path.join(dest_dir, "removed-record.txt")
rec_lines = []
n_removed = 0
n_absent = 0

for rel, want_sha, act in actions:
    if act == "ALREADY-ABSENT":
        line = "ALREADY-ABSENT\t%s\t%s\t-\n" % (rel, want_sha)
        rec_lines.append(line)
        print("ALREADY-ABSENT %s sha=%s" % (rel, want_sha))
        n_absent += 1
        continue
    src = os.path.join(app_dir, rel)
    bak = os.path.join(removed_root, rel)
    os.makedirs(os.path.dirname(bak), exist_ok=True)
    if os.path.lexists(bak):
        if not os.path.isfile(bak) or os.path.islink(bak) or file_sha(bak) != want_sha:
            sys.stderr.write("BACKUP-COLLISION " + rel + "\n")
            sys.exit(1)
    else:
        shutil.copy2(src, bak)
    if file_sha(bak) != want_sha:
        sys.stderr.write("BACKUP-VERIFY-FAILED " + rel + "\n")
        sys.exit(1)
    # Single-file unlink only; never rm -rf or globs
    os.unlink(src)
    line = "REMOVED\t%s\t%s\t%s\n" % (rel, want_sha, bak)
    rec_lines.append(line)
    print("REMOVED %s sha=%s backup=%s" % (rel, want_sha, bak))
    n_removed += 1

with open(record_path, "w", encoding="utf-8") as fh:
    fh.writelines(rec_lines)
print("REMOVE-LISTED-OK removed=%d already_absent=%d" % (n_removed, n_absent))
PY
