#!/usr/bin/env bash
# Biz publish step 2: clone the recorded commit, test, scan, and build twice.
# Source: https://github.com/CoNET-project/SilentPassUI.git branch cashtrees.
# --domain-fence and --check-record return before any pin check and do not build.
# Usage:
#   2-server-build.sh --domain-fence DIR
#   2-server-build.sh --check-record --record FILE --record-sha256 HEX
#   2-server-build.sh --record FILE --record-sha256 HEX --work-dir DIR
set -euo pipefail
export LC_ALL=C
umask 022

NODE_PIN="v22.23.3"
YARN_PIN="1.22.22"
TOOL_PATH_PIN="$HOME/toolchains/node-v22.23.3-linux-x64/bin"
NODE_BIN_SHA_PIN="fde6a4bf8d0562f7751d1a2d6cb9b417c4cfe107bbcb0aa3e9a24e125e348f48"
QA_FROZEN_COMMIT_PIN="62c3e2a83da669ec8366b08906202782d663b9d2"
QA_TOOL_SHA_PIN="553747bf4eae3731a0c58c8137328722729c33243fb31ae5d4d086fbfd533770"
QA_LIST_SHA_PIN="afe7b512bc13fcc027febb6714e6d39449b51740d700e0f0db7f071e6e78d623"
REPO_URL="https://github.com/CoNET-project/SilentPassUI.git"
BRANCH="cashtrees"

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
domain_fence() {
  python3 - "$1" <<'PY'
import os, re, sys
root = sys.argv[1]
at = chr(64)
support = "support" + at + "beamio.app"
allowed = {"beamio.app", "www.beamio.app", "biz.beamio.app", "beamio.ca", "biz.beamio.ca"}
host_re = re.compile(r"(?<![\w.-])(?:[A-Za-z0-9-]+\.)*beamio\.(?:app|ca)(?![\w.-])")
if not os.path.isdir(root):
    sys.stderr.write("DOMAIN-FENCE-REJECTED\n")
    sys.exit(1)
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d != "node_modules"]
    for name in filenames:
        path = os.path.join(dirpath, name)
        if os.path.islink(path):
            continue
        try:
            text = open(path, "r", encoding="utf-8", errors="replace").read()
        except OSError:
            sys.stderr.write("DOMAIN-FENCE-REJECTED\n")
            sys.exit(1)
        if support in text:
            sys.stderr.write("SUPPORT-MAILBOX-PRESENT\n")
            sys.exit(1)
        cleaned = text.replace("com.beamio.app", "COM_PLACEHOLDER")
        hosts = set(host_re.findall(cleaned))
        if not hosts.issubset(allowed):
            sys.stderr.write("DOMAIN-FENCE-REJECTED\n")
            sys.exit(1)
print("DOMAIN-FENCE-OK")
PY
}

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

stage_record() {
  printf '%s' "$RECORD_SHA" | grep -Eq '^[0-9a-f]{64}$' || usage_fail "record sha256 has wrong format"
  REC_COPY="$(mktemp)"
  trap 'rm -f "$REC_COPY"' EXIT
  cp "$RECORD_FILE" "$REC_COPY"
  chmod 600 "$REC_COPY"
  [ "$(hash_file "$REC_COPY")" = "$RECORD_SHA" ] || { echo "RECORD-SHA-MISMATCH" >&2; exit 1; }
  load_record "$REC_COPY"
  rm -f "$REC_COPY"
}

RECORD_FILE=""
RECORD_SHA=""
WORK_DIR=""
FENCE_DIR=""
CHECK_RECORD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD_FILE="${2:-}"; shift 2 ;;
    --record-sha256) RECORD_SHA="${2:-}"; shift 2 ;;
    --work-dir) WORK_DIR="${2:-}"; shift 2 ;;
    --domain-fence) FENCE_DIR="${2:-}"; shift 2 ;;
    --check-record) CHECK_RECORD=1; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

if [ -n "$FENCE_DIR" ]; then
  domain_fence "$FENCE_DIR"
  exit 0
fi
if [ "$CHECK_RECORD" -eq 1 ]; then
  [ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] || usage_fail "--record and --record-sha256 are required"
  stage_record
  echo "RECORD-OK"
  exit 0
fi

[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] && [ -n "$WORK_DIR" ] || usage_fail "--record, --record-sha256 and --work-dir are required"
stage_record
require_pin NODE_PIN "$NODE_PIN"
require_pin YARN_PIN "$YARN_PIN"
require_pin TOOL_PATH_PIN "$TOOL_PATH_PIN"
require_pin NODE_BIN_SHA_PIN "$NODE_BIN_SHA_PIN"
require_pin QA_FROZEN_COMMIT_PIN "$QA_FROZEN_COMMIT_PIN"
require_pin QA_TOOL_SHA_PIN "$QA_TOOL_SHA_PIN"
require_pin QA_LIST_SHA_PIN "$QA_LIST_SHA_PIN"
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
[ "$COMMIT" = "$QA_FROZEN_COMMIT_PIN" ] || { echo "QA-COMMIT-PIN-MISMATCH" >&2; exit 1; }
assert_git_host "$REPO_URL"

mkdir -p "$WORK_DIR"
CLONE="$WORK_DIR/src"
git clone --branch "$BRANCH" "$REPO_URL" "$CLONE"
git -C "$CLONE" checkout --detach "$COMMIT"
[ "$(git -C "$CLONE" rev-parse HEAD)" = "$COMMIT" ] || { echo "CHECKOUT-MISMATCH" >&2; exit 1; }
[ "$(git -C "$CLONE" rev-parse HEAD^{tree})" = "$TREE" ] || { echo "TREE-MISMATCH" >&2; exit 1; }
[ "$(git -C "$CLONE" rev-parse HEAD^)" = "$PARENT" ] || { echo "PARENT-MISMATCH" >&2; exit 1; }
python3 - "$CLONE/package.json" "$VERSION" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], "r", encoding="utf-8"))
if doc.get("name") != "beamioBiz" or doc.get("homepage") != "/biz" or doc.get("version") != sys.argv[2]:
    sys.stderr.write("PACKAGE-IDENTITY-MISMATCH\n")
    sys.exit(1)
PY
[ "$(hash_file "$CLONE/yarn.lock")" = "$YARN_LOCK_SHA" ] || { echo "YARN-LOCK-MISMATCH" >&2; exit 1; }
(
  cd "$CLONE"
  yarn install --frozen-lockfile --non-interactive
  CI=true yarn test --watchAll=false
)
TOOL_DIR="$WORK_DIR/qa-tool"
mkdir -p "$TOOL_DIR"
git -C "$CLONE" cat-file blob "${COMMIT}:scripts/qa-freeze-check.js" > "$TOOL_DIR/qa-freeze-check.js"
git -C "$CLONE" cat-file blob "${COMMIT}:scripts/qa-identifier-list.json" > "$TOOL_DIR/qa-identifier-list.json"
[ "$(hash_file "$TOOL_DIR/qa-freeze-check.js")" = "$QA_TOOL_SHA_PIN" ] || { echo "QA-TOOL-PIN-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$TOOL_DIR/qa-identifier-list.json")" = "$QA_LIST_SHA_PIN" ] || { echo "QA-LIST-PIN-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$CLONE/scripts/qa-freeze-check.js")" = "$QA_TOOL_SHA_PIN" ] || { echo "QA-TOOL-PIN-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$CLONE/scripts/qa-identifier-list.json")" = "$QA_LIST_SHA_PIN" ] || { echo "QA-LIST-PIN-MISMATCH" >&2; exit 1; }
EMPTY="$WORK_DIR/empty-workdir"
mkdir -p "$EMPTY"
SCAN_JSON="$WORK_DIR/qa-scan.json"
set +e
node "$TOOL_DIR/qa-freeze-check.js" --commit "$COMMIT" --repo "$CLONE" --workdir "$EMPTY" --out "$SCAN_JSON"
scan_rc=$?
set -e
[ "$scan_rc" -eq 0 ] || { echo "QA-SCAN-FAILED" >&2; exit 1; }
python3 - "$SCAN_JSON" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], "r", encoding="utf-8"))
path_total = (doc.get("pathHits") or {}).get("total", 1)
if doc.get("verdict") != "PASS" or doc.get("totalHits") not in (0, "0") or path_total not in (0, "0"):
    sys.stderr.write("QA-SCAN-FAILED\n")
    sys.exit(1)
if doc.get("scripts", {}).get("issues") not in ([], None):
    sys.stderr.write("QA-SCAN-FAILED\n")
    sys.exit(1)
PY

run_one_negctl() {
  local label="$1" neg_commit="$2" report="$3"
  local empty rc
  empty="$(mktemp -d)"
  set +e
  node "$TOOL_DIR/qa-freeze-check.js" --commit "$neg_commit" --repo "$CLONE" --workdir "$empty" --out "$report"
  rc=$?
  set -e
  rm -rf "$empty"
  [ "$rc" -eq 1 ] || { echo "NEGCTL-DID-NOT-FAIL:$label" >&2; exit 1; }
  python3 - "$label" "$report" <<'PY'
import json, sys
label, path = sys.argv[1], sys.argv[2]
doc = json.load(open(path, "r", encoding="utf-8"))
blob = json.dumps(doc)
if doc.get("verdict") != "FAIL":
    sys.stderr.write("NEGCTL-NOT-FAIL\n")
    sys.exit(1)
if label == "content" and not (doc.get("topFiles") or []):
    sys.stderr.write("NEGCTL-MISS\n")
    sys.exit(1)
if label == "path":
    total = (doc.get("pathHits") or {}).get("total", 0)
    if int(total) < 1 and "src/qa/probe.ts" not in blob:
        sys.stderr.write("NEGCTL-MISS\n")
        sys.exit(1)
if label == "script":
    issues = (doc.get("scripts") or {}).get("issues") or []
    if len(issues) < 1 and "qa:probe" not in blob:
        sys.stderr.write("NEGCTL-MISS\n")
        sys.exit(1)
if label == "lock" and "qaHookProbe" not in blob and "qaFakePkg" not in blob:
    sys.stderr.write("NEGCTL-MISS\n")
    sys.exit(1)
print("NEGCTL-FAIL-OK " + label)
PY
}

plant_negctls() {
  local export_name neg_email
  export_name="$(python3 - "$TOOL_DIR/qa-identifier-list.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], "r", encoding="utf-8"))
names = doc.get("exportNames") or []
if not names:
    sys.stderr.write("NEGCTL-LIST-EMPTY\n")
    sys.exit(1)
print(names[0])
PY
)"
  neg_email="negctl-local"
  local src_file
  src_file="$(git -C "$CLONE" ls-files 'src/*.ts' 'src/*.tsx' 'src/*.js' | sed -n '1p')"
  [ -n "$src_file" ] || { echo "NEGCTL-NO-SOURCE" >&2; exit 1; }
  local idx
  idx="$(mktemp)"
  GIT_INDEX_FILE="$idx" git -C "$CLONE" read-tree HEAD
  # content
  local planted="$WORK_DIR/planted-src"
  cp "$CLONE/$src_file" "$planted"
  printf '\nvoid %s;\n' "$export_name" >> "$planted"
  local blob tree commit
  blob="$(git -C "$CLONE" hash-object -w "$planted")"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$CLONE" ls-tree -r --name-only HEAD >/dev/null; GIT_INDEX_FILE="$idx" git -C "$CLONE" update-index --cacheinfo "100644,$blob,$src_file" && GIT_INDEX_FILE="$idx" git -C "$CLONE" write-tree)"
  commit="$(GIT_AUTHOR_NAME=negctl GIT_AUTHOR_EMAIL="$neg_email" GIT_COMMITTER_NAME=negctl GIT_COMMITTER_EMAIL="$neg_email" git -C "$CLONE" commit-tree "$tree" -p "$COMMIT" -m "local content probe")"
  run_one_negctl content "$commit" "$WORK_DIR/negctl-content.json"
  # path
  printf 'export {}\n' > "$WORK_DIR/probe.ts"
  blob="$(git -C "$CLONE" hash-object -w "$WORK_DIR/probe.ts")"
  GIT_INDEX_FILE="$idx" git -C "$CLONE" read-tree HEAD
  GIT_INDEX_FILE="$idx" git -C "$CLONE" update-index --add --cacheinfo "100644,$blob,src/qa/probe.ts"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$CLONE" write-tree)"
  commit="$(GIT_AUTHOR_NAME=negctl GIT_AUTHOR_EMAIL="$neg_email" GIT_COMMITTER_NAME=negctl GIT_COMMITTER_EMAIL="$neg_email" git -C "$CLONE" commit-tree "$tree" -p "$COMMIT" -m "local path probe")"
  run_one_negctl path "$commit" "$WORK_DIR/negctl-path.json"
  # script name in package.json
  python3 - "$CLONE/package.json" "$WORK_DIR/package.probe.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], "r", encoding="utf-8"))
doc.setdefault("scripts", {})["qa:probe"] = "echo 1"
json.dump(doc, open(sys.argv[2], "w", encoding="utf-8"))
PY
  blob="$(git -C "$CLONE" hash-object -w "$WORK_DIR/package.probe.json")"
  GIT_INDEX_FILE="$idx" git -C "$CLONE" read-tree HEAD
  GIT_INDEX_FILE="$idx" git -C "$CLONE" update-index --cacheinfo "100644,$blob,package.json"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$CLONE" write-tree)"
  commit="$(GIT_AUTHOR_NAME=negctl GIT_AUTHOR_EMAIL="$neg_email" GIT_COMMITTER_NAME=negctl GIT_COMMITTER_EMAIL="$neg_email" git -C "$CLONE" commit-tree "$tree" -p "$COMMIT" -m "local script probe")"
  run_one_negctl script "$commit" "$WORK_DIR/negctl-script.json"
  # yarn.lock fake integrity that is not a real SRI line
  cp "$CLONE/yarn.lock" "$WORK_DIR/yarn.probe.lock"
  printf '  integrity qaHookProbe\nqaFakePkg\n' >> "$WORK_DIR/yarn.probe.lock"
  blob="$(git -C "$CLONE" hash-object -w "$WORK_DIR/yarn.probe.lock")"
  GIT_INDEX_FILE="$idx" git -C "$CLONE" read-tree HEAD
  GIT_INDEX_FILE="$idx" git -C "$CLONE" update-index --cacheinfo "100644,$blob,yarn.lock"
  tree="$(GIT_INDEX_FILE="$idx" git -C "$CLONE" write-tree)"
  commit="$(GIT_AUTHOR_NAME=negctl GIT_AUTHOR_EMAIL="$neg_email" GIT_COMMITTER_NAME=negctl GIT_COMMITTER_EMAIL="$neg_email" git -C "$CLONE" commit-tree "$tree" -p "$COMMIT" -m "local lock probe")"
  run_one_negctl lock "$commit" "$WORK_DIR/negctl-lock.json"
  rm -f "$idx"
}
plant_negctls

build_tree() {
  local dest="$1"
  rm -rf "$dest"
  mkdir -p "$dest"
  (
    cd "$CLONE"
    CI=false env=production BUILD_PATH="$dest" yarn build:react
  )
  : > "$dest/../maps-deleted.txt"
  find "$dest" -type f -name '*.map' | sort > "$WORK_DIR/maps-deleted.txt"
  find "$dest" -type f -name '*.map' -delete
  python3 - "$dest" "$dest/web-files.sha256" <<'PY'
import hashlib, os, sys
root, out = sys.argv[1], sys.argv[2]
rows = []
for dirpath, dirnames, filenames in os.walk(root):
    for name in filenames:
        if name == "web-files.sha256":
            continue
        path = os.path.join(dirpath, name)
        if os.path.islink(path):
            sys.stderr.write("SYMLINK-REJECTED\n")
            sys.exit(1)
        rel = os.path.relpath(path, root)
        h = hashlib.sha256()
        with open(path, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                h.update(chunk)
        rows.append(h.hexdigest() + "  ./" + rel)
rows.sort(key=lambda line: line.split("  ./", 1)[1])
with open(out, "w", encoding="utf-8") as fh:
    for line in rows:
        fh.write(line + "\n")
PY
}
build_tree "$WORK_DIR/build-a"
cp "$WORK_DIR/maps-deleted.txt" "$WORK_DIR/build-a-maps-deleted.txt"
build_tree "$WORK_DIR/build-b"
cmp "$WORK_DIR/build-a/web-files.sha256" "$WORK_DIR/build-b/web-files.sha256" || { echo "DOUBLE-BUILD-MISMATCH" >&2; exit 1; }
domain_fence "$WORK_DIR/build-a"
count="$(wc -l < "$WORK_DIR/build-a/web-files.sha256" | tr -d ' ')"
[ "$count" = "$PUBLISH_COUNT" ] || { echo "PUBLISH-COUNT-MISMATCH" >&2; exit 1; }
[ "$(hash_file "$WORK_DIR/build-a/web-files.sha256")" = "$MANIFEST_SHA" ] || { echo "MANIFEST-SHA-MISMATCH" >&2; exit 1; }
[ -z "$(git -C "$CLONE" status --porcelain)" ] || { echo "TREE-DIRTY-AFTER-BUILD" >&2; exit 1; }
echo "BUILD-ACCEPTED"
