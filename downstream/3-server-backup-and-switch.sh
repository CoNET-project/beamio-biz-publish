#!/usr/bin/env bash
# Biz publish step 3: back up the live directory, then switch in an accepted release.
# APP_DIR default /var/www/biz.beamio.app/biz is a server directory name, not a hostname.
# Write order: new files, then changed files other than index.html, then index.html.
# Never uses rsync --delete. A path present only in the baseline is recorded and left in place.
# Usage:
#   3-server-backup-and-switch.sh --record FILE --record-sha256 HEX --release-dir DIR --baseline-manifest FILE --dry-run
#   3-server-backup-and-switch.sh --record FILE --record-sha256 HEX --release-dir DIR --baseline-manifest FILE --before-readback DIR --backup-id ID
# Optional stand-ins for a local rehearsal: --app-dir DIR --backup-root DIR
# On the server, omit those two and the defaults above are used.
set -euo pipefail
export LC_ALL=C
umask 022

APP_DIR="/var/www/biz.beamio.app/biz"
BACKUP_ROOT="${HOME}/biz-backups"
RELEASE_DIR=""
BASELINE_MANIFEST=""
RECORD_FILE=""
RECORD_SHA=""
BEFORE_READBACK=""
BACKUP_ID=""
DRY_RUN=0
CHECK_RECORD=0

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }
owner_pair() { if stat -c '%u' "$1" >/dev/null 2>&1; then stat -c '%u:%g' "$1"; else stat -f '%u:%g' "$1"; fi; }
mtime_of() { if stat -c '%Y' "$1" >/dev/null 2>&1; then stat -c '%Y' "$1"; else stat -f '%m' "$1"; fi; }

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
    --release-dir) RELEASE_DIR="${2:-}"; shift 2 ;;
    --baseline-manifest) BASELINE_MANIFEST="${2:-}"; shift 2 ;;
    --before-readback) BEFORE_READBACK="${2:-}"; shift 2 ;;
    --backup-id) BACKUP_ID="${2:-}"; shift 2 ;;
    --app-dir) APP_DIR="${2:-}"; shift 2 ;;
    --backup-root) BACKUP_ROOT="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --check-record) CHECK_RECORD=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
printf '%s' "$RECORD_SHA" | grep -Eq '^[0-9a-f]{64}$' || usage_fail "record sha256 has wrong format"
REC_COPY="$(mktemp)"
trap 'rm -f "$REC_COPY"' EXIT
cp "$RECORD_FILE" "$REC_COPY"
chmod 600 "$REC_COPY"
[ "$(hash_file "$REC_COPY")" = "$RECORD_SHA" ] || { echo "RECORD-SHA-MISMATCH" >&2; exit 1; }
load_record "$REC_COPY"
if [ "$CHECK_RECORD" -eq 1 ]; then
  echo "RECORD-OK"
  exit 0
fi

[ -n "$RELEASE_DIR" ] && [ -n "$BASELINE_MANIFEST" ] || usage_fail "--release-dir and --baseline-manifest are required"
case "$APP_DIR" in /*) ;; *) usage_fail "app dir must be absolute" ;; esac
case "$BACKUP_ROOT" in /*) ;; *) usage_fail "backup root must be absolute" ;; esac
case "$RELEASE_DIR" in /*) ;; *) usage_fail "release dir must be absolute" ;; esac
[ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || usage_fail "app dir missing or a symlink"
[ -d "$RELEASE_DIR" ] && [ ! -L "$RELEASE_DIR" ] || usage_fail "release dir missing or a symlink"
[ -f "$BASELINE_MANIFEST" ] && [ ! -L "$BASELINE_MANIFEST" ] || usage_fail "baseline manifest missing or a symlink"
[ -f "$RELEASE_DIR/web-files.sha256" ] && [ ! -L "$RELEASE_DIR/web-files.sha256" ] || usage_fail "release manifest missing"
[ "$(owner_pair "$APP_DIR")" = "$(id -u):$(id -g)" ] || usage_fail "app dir is not owned by the current user"

COMMIT10="$(printf '%s' "$COMMIT" | cut -c1-10)"
ver_re="${VERSION//./[.]}"
BACKUP_RE="^biz-${ver_re}-${COMMIT10}-[0-9]{8}$"
if [ -z "$BACKUP_ID" ]; then
  BACKUP_ID="biz-${VERSION}-${COMMIT10}-$(date -u +%Y%m%d)"
fi
printf '%s' "$BACKUP_ID" | grep -Eq -- "$BACKUP_RE" || usage_fail "backup id does not match biz-<version>-<commit10>-<yyyymmdd>"
[ "$(hash_file "$BASELINE_MANIFEST")" = "$BASE_MANIFEST_SHA" ] || { echo "BASELINE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$RELEASE_DIR/web-files.sha256")" = "$MANIFEST_SHA" ] || { echo "RELEASE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }

if [ "$DRY_RUN" -eq 0 ]; then
  [ -n "$BEFORE_READBACK" ] || usage_fail "formal switch requires --before-readback"
  [ -f "$BEFORE_READBACK/READBACK-RESULT.txt" ] || usage_fail "before readback result missing"
  rb_result=""; rb_mode=""; rb_sha=""
  while IFS= read -r line; do
    case "$line" in
      result=*) rb_result="${line#result=}" ;;
      mode=*) rb_mode="${line#mode=}" ;;
      record_sha256=*) rb_sha="${line#record_sha256=}" ;;
    esac
  done < "$BEFORE_READBACK/READBACK-RESULT.txt"
  [ "$rb_result" = "OK" ] && [ "$rb_mode" = "before" ] && [ "$rb_sha" = "$RECORD_SHA" ] || { echo "BEFORE-READBACK-MISMATCH" >&2; exit 1; }
  now="$(date -u +%s)"
  rb_mtime="$(mtime_of "$BEFORE_READBACK/READBACK-RESULT.txt")"
  [ $((now - rb_mtime)) -le 3600 ] || { echo "BEFORE-READBACK-STALE" >&2; exit 1; }
fi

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

WORK="$(mktemp -d)"
trap 'rm -f "$REC_COPY"; rm -rf "$WORK"; cleanup_lock' EXIT
export APP_DIR RELEASE_DIR BASELINE_MANIFEST WORK
export BASE_MAIN BASE_INDEX_SHA BASE_PUBLISH_COUNT NEW_MAIN NEW_MAIN_SHA NEW_INDEX_SHA PUBLISH_COUNT
python3 - <<'PY'
import hashlib, os, re, sys
app = os.environ["APP_DIR"]
rel = os.environ["RELEASE_DIR"]
work = os.environ["WORK"]
pat = re.compile(r"^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$")

def load(path):
    rows = {}
    n = 0
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw[:-1] if raw.endswith("\n") else raw
            if line == "":
                continue
            n += 1
            if not pat.match(line):
                sys.stderr.write("MANIFEST-LINE-REJECTED\n")
                sys.exit(1)
            digest, name = line.split("  ./", 1)
            if name in rows or name.endswith(".gz") or name.endswith(".br"):
                sys.stderr.write("MANIFEST-LINE-REJECTED\n")
                sys.exit(1)
            rows[name] = digest
    return rows, n

def file_sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def refuse_links(root):
    for dirpath, dirnames, filenames in os.walk(root):
        for name in list(dirnames) + filenames:
            if os.path.islink(os.path.join(dirpath, name)):
                sys.stderr.write("SYMLINK-REJECTED\n")
                sys.exit(1)

base, base_n = load(os.environ["BASELINE_MANIFEST"])
release, rel_n = load(os.path.join(rel, "web-files.sha256"))
if str(base_n) != os.environ["BASE_PUBLISH_COUNT"] or str(rel_n) != os.environ["PUBLISH_COUNT"]:
    sys.stderr.write("PUBLISH-COUNT-MISMATCH\n")
    sys.exit(1)
if base.get("index.html") != os.environ["BASE_INDEX_SHA"]:
    sys.stderr.write("BASE-INDEX-SHA-MISMATCH\n")
    sys.exit(1)
if release.get("index.html") != os.environ["NEW_INDEX_SHA"]:
    sys.stderr.write("NEW-INDEX-SHA-MISMATCH\n")
    sys.exit(1)
main_rel = "static/js/" + os.environ["NEW_MAIN"]
if release.get(main_rel) != os.environ["NEW_MAIN_SHA"]:
    sys.stderr.write("NEW-MAIN-SHA-MISMATCH\n")
    sys.exit(1)
base_main = "static/js/" + os.environ["BASE_MAIN"]
if base_main not in base:
    sys.stderr.write("BASE-MAIN-MISSING\n")
    sys.exit(1)
refuse_links(app)
refuse_links(rel)
for name, digest in release.items():
    path = os.path.join(rel, name)
    if not os.path.isfile(path) or os.path.islink(path) or file_sha(path) != digest:
        sys.stderr.write("RELEASE-BYTES-MISMATCH\n")
        sys.exit(1)
    if os.path.lexists(path + ".gz") or os.path.lexists(path + ".br"):
        sys.stderr.write("COMPRESSED-SIDECAR-REJECTED\n")
        sys.exit(1)
added, changed, unchanged, removed = [], [], [], []
for name in sorted(set(base) | set(release)):
    if name not in base:
        added.append(name)
    elif name not in release:
        removed.append(name)
    elif base[name] != release[name]:
        changed.append(name)
    else:
        unchanged.append(name)
plan = [n for n in added if n != "index.html"] + [n for n in changed if n != "index.html"]
if "index.html" in added or "index.html" in changed:
    plan.append("index.html")
print("CLASS added=%d" % len(added))
print("CLASS changed=%d" % len(changed))
print("CLASS unchanged=%d" % len(unchanged))
print("CLASS removed=%d" % len(removed))
for n in plan:
    print("PLAN " + n)
for kind, rows in (("added", added), ("changed", changed), ("unchanged", unchanged), ("removed", removed), ("plan", plan)):
    with open(os.path.join(work, kind + ".list"), "w", encoding="utf-8") as fh:
        for row in rows:
            fh.write(row + "\n")
PY

if [ "$DRY_RUN" -eq 1 ]; then
  echo "DRY-RUN-OK backup-id=$BACKUP_ID"
  exit 0
fi

DEST="$BACKUP_ROOT/$BACKUP_ID"
[ ! -e "$DEST" ] || { echo "BACKUP-ID-EXISTS" >&2; exit 1; }
mkdir "$DEST"
cp "$WORK/added.list" "$WORK/changed.list" "$WORK/unchanged.list" "$WORK/removed.list" "$DEST/"
python3 - "$APP_DIR" "$DEST/tree" <<'PY'
import os, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst)
for dirpath, dirnames, filenames in os.walk(src):
    rel = os.path.relpath(dirpath, src)
    target = dst if rel == "." else os.path.join(dst, rel)
    os.makedirs(target, exist_ok=True)
    for name in filenames:
        sp = os.path.join(dirpath, name)
        if os.path.islink(sp):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
        shutil.copy2(sp, os.path.join(target, name))
PY

: > "$DEST/switch-order.txt"
apply_one() {
  local rel="$1" dest tmp
  dest="$APP_DIR/$rel"
  mkdir -p "$(dirname "$dest")"
  tmp="$(mktemp "${APP_DIR}/.beamio-release.XXXXXX")"
  cp "$RELEASE_DIR/$rel" "$tmp"
  mv -f "$tmp" "$dest"
  printf '%s\n' "$rel" >> "$DEST/switch-order.txt"
}
while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  case "$rel" in
    index.html) ;;
    *) apply_one "$rel" ;;
  esac
done < "$WORK/plan.list"
if grep -qx 'index.html' "$WORK/plan.list"; then
  apply_one "index.html"
  [ "$(tail -n 1 "$DEST/switch-order.txt")" = "index.html" ] || { echo "INDEX-NOT-LAST" >&2; exit 1; }
fi

export APP_DIR RELEASE_DIR
python3 - <<'PY'
import hashlib, os, sys
app = os.environ["APP_DIR"]
rel = os.environ["RELEASE_DIR"]
def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()
with open(os.path.join(rel, "web-files.sha256"), "r", encoding="utf-8") as fh:
    for raw in fh:
        line = raw[:-1] if raw.endswith("\n") else raw
        if line == "":
            continue
        digest, name = line.split("  ./", 1)
        got = sha(os.path.join(app, name))
        if got != digest:
            sys.stderr.write("POST-SWITCH-HASH-MISMATCH\n")
            sys.exit(1)
print("SWITCH-OK")
PY
echo "SWITCH-OK backup-id=$BACKUP_ID"
