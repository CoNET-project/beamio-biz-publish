#!/usr/bin/env bash
# Biz publish step 1: read-only precheck before the build, and again before the switch.
# APP_DIR default /var/www/biz.beamio.app/biz is a server directory name, not a hostname.
# Usage:
#   1-server-precheck.sh --record FILE --record-sha256 HEX --phase pre [--baseline-manifest FILE] [--app-dir DIR]
#   1-server-precheck.sh --record FILE --record-sha256 HEX --phase post --release-dir DIR
set -euo pipefail
export LC_ALL=C
umask 022

NODE_PIN="v22.23.3"
YARN_PIN="1.22.22"
TOOL_PATH_PIN="$HOME/toolchains/node-v22.23.3-linux-x64/bin"
NODE_BIN_SHA_PIN="fde6a4bf8d0562f7751d1a2d6cb9b417c4cfe107bbcb0aa3e9a24e125e348f48"
APP_DIR="/var/www/biz.beamio.app/biz"
BASELINE_MANIFEST="$HOME/biz-rel-0.55.342-62c3e2a83d/work/build-a/web-files.sha256"
REPO_URL="https://github.com/CoNET-project/SilentPassUI.git"
BRANCH="cashtrees"
KNOWN_BASE_VERSION="0.55.342"
KNOWN_BASE_COMMIT="62c3e2a83da669ec8366b08906202782d663b9d2"
KNOWN_BASE_INDEX_SHA="92165d9f26fd847a7ddf9f3d15db5ff5b41ceee14a2717456f970c0d3c62dd28"
KNOWN_BASE_MAIN="main.f3defa54.js"
KNOWN_BASE_MAIN_SHA="ac9758261870551e702c490f9b9c32c2e2ebffeefcef7209bfea46070c1ed6d2"
KNOWN_BASE_MANIFEST_SHA="4c2202acfc18ce445eb253cf790c3c3be1b50eec0ad6decafb0f78ccd664ee5e"
KNOWN_BASE_COUNT="85"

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
assert_git_host() {
  python3 - "$1" <<'PY'
import sys
from urllib.parse import urlparse
u = urlparse(sys.argv[1])
host = (u.hostname or "").lower()
if u.scheme != "https" or u.username or u.password or host != "github.com" or u.port not in (None, 443):
    sys.stderr.write("HOST-REFUSED\n")
    sys.exit(1)
PY
}

require_pin NODE_PIN "$NODE_PIN"
require_pin YARN_PIN "$YARN_PIN"
require_pin TOOL_PATH_PIN "$TOOL_PATH_PIN"
require_pin NODE_BIN_SHA_PIN "$NODE_BIN_SHA_PIN"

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
    --baseline-manifest) BASELINE_MANIFEST="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done
[ "$PHASE" = "pre" ] || [ "$PHASE" = "post" ] || usage_fail "--phase pre or post is required"
[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
check_ops_conf
case "$TOOL_PATH_PIN" in
  /*) ;;
  *) echo "pin not set: TOOL_PATH_PIN" >&2; exit 1 ;;
esac
NODE_BIN="$TOOL_PATH_PIN/node"
[ -f "$NODE_BIN" ] && [ ! -L "$NODE_BIN" ] || { echo "NODE-BIN-SHA-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$NODE_BIN")" = "$NODE_BIN_SHA_PIN" ] || { echo "NODE-BIN-SHA-MISMATCH" >&2; exit 1; }
export PATH="${TOOL_PATH_PIN}:${PATH}"
[ "$("$NODE_BIN" -v)" = "$NODE_PIN" ] || { echo "NODE-PIN-MISMATCH" >&2; exit 1; }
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
assert_git_host "$REPO_URL"
remote="$(git ls-remote "$REPO_URL" "refs/heads/$BRANCH")"
[ "$(printf '%s' "$remote" | awk '{print $1}')" = "$COMMIT" ] || { echo "REMOTE-HEAD-MISMATCH" >&2; exit 1; }
if [ "$PHASE" = "pre" ]; then
  [ -f "$BASELINE_MANIFEST" ] && [ ! -L "$BASELINE_MANIFEST" ] || { echo "BASELINE-MANIFEST-MISSING" >&2; exit 1; }
  [ "$(hash_file "$BASELINE_MANIFEST")" = "$KNOWN_BASE_MANIFEST_SHA" ] || { echo "BASELINE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }
  [ -d "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || { echo "LIVE-APP-DIR-MISSING" >&2; exit 1; }
  if command -v sha256sum >/dev/null 2>&1; then
    ( cd "$APP_DIR" && sha256sum --strict --quiet -c "$BASELINE_MANIFEST" ) || { echo "LIVE-BASELINE-MISMATCH" >&2; exit 1; }
  fi
  python3 - "$APP_DIR" "$BASELINE_MANIFEST" "$KNOWN_BASE_COUNT" "$KNOWN_BASE_INDEX_SHA" "$KNOWN_BASE_MAIN" "$KNOWN_BASE_MAIN_SHA" <<'PY'
import hashlib, os, re, sys

app_dir, manifest_path, want_count, want_idx_sha, want_main, want_main_sha = sys.argv[1:7]
pat = re.compile(r"^[0-9a-f]{64}  (?:\./)?[A-Za-z0-9._/-]+$")
expected_extras = {
    "static/css/main.88033484.css.map": "1a7aa8e2814dcc4364c0b8cedd2a66891db3b1ef7a2711c0901d0fefc5369fab",
    "static/js/453.781ec70c.chunk.js.map": "b4ec71faea52234e9aa277421dc23e87182e67dbf96b5c7301d599eaa8aae84f",
    "static/js/726.0b778bf9.chunk.js.map": "c4e51ecc128c84320c49e9c7823f225dd29faf2e78951c3f9038851a204d44f0",
    "static/js/741.36bb766d.chunk.js": "dba4a5fe50a501fcd97dbf989a84134f9549ac72d6ec80950f2714a9a1224b4e",
    "static/js/741.36bb766d.chunk.js.map": "16a03a5270c736431d9e2d2d5559c61766368251e81edd3d9daa152e2527e87a",
    "static/js/741.d9d7c4ea.chunk.js.map": "1f4dd29763af8d08ef396e67f0f9c764fae63f1e8f0df66c3d09cf7c5108346f",
    "static/js/749.625c6158.chunk.js.map": "e0f450c9bdefaf2a01bb29388bae23a515608b6b009b8453ca90ae14cb2ffe06",
    "static/js/798.b386445c.chunk.js.map": "5b2bf23c17970d7a0464a933452c18de270a331e7b32b5c2a90b9b7b5ca124f5",
    "static/js/833.f126019c.chunk.js.map": "d06a86c4286ba1612e6de53bdd058d33bb75838ebb9190e6759acd3a5757d367",
    "static/js/beamio-chat-gossip.4e8b5188.chunk.js.map": "5ab2f4035f3b879d94b50d521c066a12537b1d88c248aafda8919966dcb5e97b",
    "static/js/beamio-chat-gossip.ee5c484d.chunk.js": "55d806bf9eb78e4891b885d3eb1181c8f485df406188f71a2ecea66d2f3f438a",
    "static/js/beamio-chat-gossip.ee5c484d.chunk.js.map": "e7c5c8e98b8c2b4658b2e00ecec418e769b74e18b4f34f6e4cb237ef61448b0e",
    "static/js/main.9b9b50b6.js": "d42fbad38ba730aa2779423b57f9033b1529efc326466a5d3c2450e02cbdd020",
    "static/js/main.9b9b50b6.js.LICENSE.txt": "8c38a95eeb18062430d508c4548016405b077dad1df9042136501ac635ccfd2b",
    "static/js/main.9b9b50b6.js.map": "6b4206bb78c106f483bfa34fa3667e2a3963b5ace82f92c64cbc350b563368a7",
    "static/js/main.a0b1bfbb.js": "6b73ed39d1cf0b94ae22f5bd5548df9ccf4481cb9656d429af614c86437e536a",
    "static/js/main.a0b1bfbb.js.LICENSE.txt": "8c38a95eeb18062430d508c4548016405b077dad1df9042136501ac635ccfd2b",
    "static/js/main.a0b1bfbb.js.map": "65f08c231b5f054febb6153e45d55d1a91f2450866d75eedce767adb6bf22fb0",
    "static/js/main.c241107a.js": "ac13b920e4d1074b073afcf9305c3399b1f7c2114e3cf13870996850481220f6",
    "static/js/main.c241107a.js.LICENSE.txt": "8c38a95eeb18062430d508c4548016405b077dad1df9042136501ac635ccfd2b",
}

def file_sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

base = {}
with open(manifest_path, "r", encoding="utf-8") as fh:
    for raw in fh:
        line = raw[:-1] if raw.endswith("\n") else raw
        if not line:
            continue
        if not pat.match(line):
            sys.stderr.write("BASELINE-MANIFEST-LINE-REJECTED\n")
            sys.exit(1)
        digest, rel = line.split("  ", 1)
        if rel.startswith("./"):
            rel = rel[2:]
        if rel.startswith("/") or "/../" in ("/" + rel + "/") or rel in (".", "..") or rel in base:
            sys.stderr.write("BASELINE-MANIFEST-LINE-REJECTED\n")
            sys.exit(1)
        base[rel] = digest

if str(len(base)) != want_count:
    sys.stderr.write("BASELINE-MANIFEST-COUNT-MISMATCH\n")
    sys.exit(1)
if base.get("index.html") != want_idx_sha:
    sys.stderr.write("BASELINE-PIN-MISMATCH\n")
    sys.exit(1)
if base.get("static/js/" + want_main) != want_main_sha:
    sys.stderr.write("BASELINE-PIN-MISMATCH\n")
    sys.exit(1)

disk_files = {}
for dirpath, dirnames, filenames in os.walk(app_dir):
    for d in dirnames:
        if os.path.islink(os.path.join(dirpath, d)):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
    for name in filenames:
        fp = os.path.join(dirpath, name)
        if os.path.islink(fp):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
        rel = os.path.relpath(fp, app_dir)
        disk_files[rel] = file_sha(fp)

if "index.html" not in disk_files:
    sys.stderr.write("LIVE-INDEX-MISSING\n")
    sys.exit(1)
if disk_files["index.html"] != want_idx_sha:
    sys.stderr.write("LIVE-INDEX-MISMATCH\n")
    sys.exit(1)
if disk_files.get("static/js/" + want_main) != want_main_sha:
    sys.stderr.write("LIVE-MAIN-MISMATCH\n")
    sys.exit(1)

for rel, want in base.items():
    if disk_files.get(rel) != want:
        sys.stderr.write("LIVE-BASELINE-MISMATCH: " + rel + "\n")
        sys.exit(1)

extra_keys = set(disk_files.keys()) - set(base.keys())
if extra_keys != set(expected_extras.keys()):
    sys.stderr.write("UNEXPECTED-EXTRA\n")
    sys.exit(1)
for rel, want in expected_extras.items():
    if disk_files.get(rel) != want:
        sys.stderr.write("UNEXPECTED-EXTRA: " + rel + "\n")
        sys.exit(1)
PY
  echo "PRECHECK-OK phase=pre baseline=$KNOWN_BASE_COUNT extras=20"
else
  [ -n "$RELEASE_DIR" ] || usage_fail "post phase requires --release-dir"
  [ -d "$RELEASE_DIR" ] && [ ! -L "$RELEASE_DIR" ] || { echo "RELEASE-DIR-MISSING" >&2; exit 1; }
  [ -f "$RELEASE_DIR/web-files.sha256" ] && [ ! -L "$RELEASE_DIR/web-files.sha256" ] || { echo "RELEASE-MANIFEST-MISSING" >&2; exit 1; }
  [ "$(hash_file "$RELEASE_DIR/web-files.sha256")" = "$MANIFEST_SHA" ] || { echo "RELEASE-MANIFEST-SHA-MISMATCH" >&2; exit 1; }
  python3 - "$RELEASE_DIR" "$PUBLISH_COUNT" "$NEW_INDEX_SHA" "$NEW_MAIN" "$NEW_MAIN_SHA" <<'PY'
import hashlib, os, re, sys
rel_dir, want_count, want_idx_sha, want_main, want_main_sha = sys.argv[1:6]
pat = re.compile(r"^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$")
def file_sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()
manifest = {}
with open(os.path.join(rel_dir, "web-files.sha256"), "r", encoding="utf-8") as fh:
    for raw in fh:
        line = raw[:-1] if raw.endswith("\n") else raw
        if not line:
            continue
        if not pat.match(line):
            sys.stderr.write("RELEASE-MANIFEST-LINE-REJECTED\n")
            sys.exit(1)
        digest, rel = line.split("  ./", 1)
        if rel in manifest:
            sys.stderr.write("RELEASE-MANIFEST-LINE-REJECTED\n")
            sys.exit(1)
        manifest[rel] = digest
if str(len(manifest)) != want_count:
    sys.stderr.write("RELEASE-COUNT-MISMATCH\n")
    sys.exit(1)
if manifest.get("index.html") != want_idx_sha or manifest.get("static/js/" + want_main) != want_main_sha:
    sys.stderr.write("RELEASE-HASH-MISMATCH\n")
    sys.exit(1)
disk = {}
for dirpath, dirnames, filenames in os.walk(rel_dir):
    for d in dirnames:
        if os.path.islink(os.path.join(dirpath, d)):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
    for name in filenames:
        fp = os.path.join(dirpath, name)
        if os.path.islink(fp):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
        rel = os.path.relpath(fp, rel_dir)
        if rel == "web-files.sha256":
            continue
        disk[rel] = file_sha(fp)
if disk != manifest:
    sys.stderr.write("RELEASE-BYTES-MISMATCH\n")
    sys.exit(1)
PY
  echo "PRECHECK-OK phase=post"
fi
