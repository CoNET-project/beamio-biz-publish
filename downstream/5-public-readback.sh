#!/usr/bin/env bash
# Biz publish step 5: read-only GET of https://biz.beamio.ca/biz/ only.
# Any other host, including beamio.app and its subdomains and bare beamio.ca, is refused.
# Exit 0 = READBACK-OK. Exit 1 = mismatch. Exit 3 = CACHE-UNCERTAIN.
# Usage:
#   5-public-readback.sh --check-host URL
#   5-public-readback.sh --judge-cache FILE
#   5-public-readback.sh --record FILE --record-sha256 HEX --manifest FILE before|after
# before writes READBACK-RESULT.txt only when the result is OK.
set -euo pipefail
export LC_ALL=C
umask 022

ALLOWED_HOST="biz.beamio.ca"
URL_PREFIX="https://biz.beamio.ca/biz"
RECORD_FILE=""
RECORD_SHA=""
MANIFEST=""
BASELINE_MANIFEST=""
MODE=""
CHECK_HOST=""
JUDGE_CACHE=""
OUT_DIR="."

hash_stdin() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'; else shasum -a 256 | awk '{print $1}'; fi; }
hash_file() { hash_stdin < "$1"; }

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

assert_host() {
  python3 - "$1" <<'PY'
import sys
from urllib.parse import urlparse
raw = sys.argv[1]
u = urlparse(raw)
host = (u.hostname or "").lower()
if u.scheme != "https" or u.username or u.password or host != "biz.beamio.ca":
    sys.stderr.write("HOST-REFUSED\n")
    sys.exit(1)
if u.port not in (None, 443):
    sys.stderr.write("HOST-REFUSED\n")
    sys.exit(1)
print("HOST-OK")
PY
}

while [ $# -gt 0 ]; do
  case "$1" in
    --record) RECORD_FILE="${2:-}"; shift 2 ;;
    --record-sha256) RECORD_SHA="${2:-}"; shift 2 ;;
    --manifest) MANIFEST="${2:-}"; shift 2 ;;
    --baseline-manifest) BASELINE_MANIFEST="${2:-}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
    --check-host) CHECK_HOST="${2:-}"; shift 2 ;;
    --judge-cache) JUDGE_CACHE="${2:-}"; shift 2 ;;
    before|after) MODE="$1"; shift ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) usage_fail "unknown argument: $1" ;;
  esac
done

if [ -n "$CHECK_HOST" ]; then
  assert_host "$CHECK_HOST"
  exit 0
fi

if [ -n "$JUDGE_CACHE" ]; then
  python3 - "$JUDGE_CACHE" <<'PY'
import sys
text = open(sys.argv[1], "r", encoding="utf-8", errors="replace").read().lower()
cc = ""
age = ""
hit = False
for line in text.splitlines():
    if line.startswith("cache-control:"):
        cc = line.split(":", 1)[1].strip()
    elif line.startswith("age:"):
        age = line.split(":", 1)[1].strip()
    elif line.startswith("cf-cache-status:") or line.startswith("x-cache:"):
        if "hit" in line:
            hit = True
fresh = ("no-store" in cc) or ("no-cache" in cc) or ("max-age=0" in cc)
if hit or (age.isdigit() and int(age) > 0) or not fresh:
    sys.stderr.write("CACHE-UNCERTAIN\n")
    sys.exit(3)
if not cc:
    sys.stderr.write("CACHE-UNCERTAIN\n")
    sys.exit(3)
print("CACHE-OK")
PY
  exit 0
fi

[ -n "$MODE" ] || usage_fail "mode before or after is required"
[ -n "$RECORD_FILE" ] && [ -n "$RECORD_SHA" ] && [ -n "$MANIFEST" ] || usage_fail "--record, --record-sha256 and --manifest are required"
assert_host "${URL_PREFIX}/"
printf '%s' "$RECORD_SHA" | grep -Eq '^[0-9a-f]{64}$' || usage_fail "record sha256 has wrong format"
REC_COPY="$(mktemp)"
trap 'rm -f "$REC_COPY"' EXIT
cp "$RECORD_FILE" "$REC_COPY"
chmod 600 "$REC_COPY"
[ "$(hash_file "$REC_COPY")" = "$RECORD_SHA" ] || { echo "RECORD-SHA-MISMATCH" >&2; exit 1; }
load_record "$REC_COPY"
[ -f "$MANIFEST" ] && [ ! -L "$MANIFEST" ] || usage_fail "manifest missing or a symlink"
if [ "$MODE" = "after" ]; then
  [ -n "$BASELINE_MANIFEST" ] && [ -f "$BASELINE_MANIFEST" ] || usage_fail "after mode requires --baseline-manifest"
fi
mkdir -p "$OUT_DIR"
FETCH="$(mktemp -d)"
trap 'rm -f "$REC_COPY"; rm -rf "$FETCH"' EXIT
python3 - "$MODE" "$MANIFEST" "${BASELINE_MANIFEST:-}" "$URL_PREFIX" "$FETCH" "$OUT_DIR" "$RECORD_SHA" "$BASE_VERSION" "$BASE_MAIN" "$NEW_MAIN" <<'PY'
import hashlib, os, re, subprocess, sys
mode, manifest, baseline, prefix, fetch, out, record_sha, base_version, base_main, new_main = sys.argv[1:11]
pat = re.compile(r"^[0-9a-f]{64}  \./[A-Za-z0-9._/-]+$")
cache_bad = False

def load(path):
    rows = {}
    with open(path, "r", encoding="utf-8") as fh:
        for raw in fh:
            line = raw[:-1] if raw.endswith("\n") else raw
            if not line:
                continue
            if not pat.match(line):
                sys.stderr.write("MANIFEST-LINE-REJECTED\n")
                sys.exit(1)
            digest, name = line.split("  ./", 1)
            rows[name] = digest
    return rows

def sha_bytes(data):
    return hashlib.sha256(data).hexdigest()

def get(url, name):
    global cache_bad
    body = os.path.join(fetch, name.replace("/", "_") + ".body")
    hdr = body + ".hdr"
    os.makedirs(os.path.dirname(body), exist_ok=True)
    proc = subprocess.run(["curl", "-sS", "-D", hdr, "-o", body, "-A", "Beamio-biz-readonly-check", "--max-time", "60", url], capture_output=True)
    if proc.returncode != 0:
        sys.stderr.write("FETCH-FAILED\n")
        sys.exit(1)
    headers = open(hdr, "r", encoding="utf-8", errors="replace").read()
    status = ""
    cc = ""
    age = ""
    hit = False
    for line in headers.splitlines():
        low = line.lower()
        if low.startswith("http/") and " " in line:
            status = line.split(" ", 2)[1]
        elif low.startswith("cache-control:"):
            cc = low.split(":", 1)[1].strip()
        elif low.startswith("age:"):
            age = low.split(":", 1)[1].strip()
        elif low.startswith("cf-cache-status:") or low.startswith("x-cache:"):
            if "hit" in low:
                hit = True
    fresh = ("no-store" in cc) or ("no-cache" in cc) or ("max-age=0" in cc)
    if hit or (age.isdigit() and int(age) > 0) or not fresh or not cc:
        cache_bad = True
    data = open(body, "rb").read()
    return status, data

rows = load(manifest)
for name, digest in sorted(rows.items()):
    status, data = get(prefix + "/" + name, name)
    if status != "200" or sha_bytes(data) != digest:
        sys.stderr.write("READBACK-MISMATCH\n")
        sys.exit(1)

if mode == "after":
    base_rows = load(baseline)
    old_name = "static/js/" + base_main
    if old_name not in base_rows:
        sys.stderr.write("BASE-MAIN-MISSING\n")
        sys.exit(1)
    status, data = get(prefix + "/" + old_name, old_name)
    if status != "200" or sha_bytes(data) != base_rows[old_name]:
        sys.stderr.write("LEGACY-MAIN-MISMATCH\n")
        sys.exit(1)
    new_name = "static/js/" + new_main
    new_body = open(os.path.join(fetch, new_name.replace("/", "_") + ".body"), "rb").read()
    text = new_body.decode("utf-8", "replace")
    at = chr(64)
    if ("support" + at + "beamio.app") in text:
        sys.stderr.write("SUPPORT-MAILBOX-PRESENT\n")
        sys.exit(1)
    cleaned = text.replace("com.beamio.app", "COM_PLACEHOLDER")
    hosts = set(re.findall(r"(?<![\w.-])(?:[A-Za-z0-9-]+\.)*beamio\.(?:app|ca)(?![\w.-])", cleaned))
    allowed = {"beamio.app", "www.beamio.app", "biz.beamio.app", "biz.beamio.ca"}
    if not hosts.issubset(allowed):
        sys.stderr.write("DOMAIN-FENCE-REJECTED\n")
        sys.exit(1)

if cache_bad:
    sys.stderr.write("CACHE-UNCERTAIN\n")
    sys.exit(3)

if mode == "before":
    tsv = os.path.join(fetch, "readback.tsv")
    with open(tsv, "w", encoding="utf-8") as fh:
        for name in sorted(rows):
            fh.write(rows[name] + "  ./" + name + "\n")
    tsv_sha = sha_bytes(open(tsv, "rb").read())
    result = os.path.join(out, "READBACK-RESULT.txt")
    with open(result, "w", encoding="utf-8") as fh:
        fh.write("result=OK\n")
        fh.write("mode=before\n")
        fh.write("base_version=%s\n" % base_version)
        fh.write("record_sha256=%s\n" % record_sha)
        fh.write("utc=%s\n" % os.popen("date -u +%Y-%m-%dT%H:%M:%SZ").read().strip())
        fh.write("tsv_sha256_biz_beamio_ca=%s\n" % tsv_sha)
print("READBACK-OK")
PY
