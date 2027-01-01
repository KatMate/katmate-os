#!/usr/bin/env bash
# KatMate OS — tests for the release download in installer/lib/release.sh
# (open problem #85). Needs no root, no disk and no network.
#
# The library is sourced unchanged, with shorter limits, against a local HTTPS
# server that misbehaves by path: it resets, falls silent, refuses, or cannot
# resume. What this cannot reach: GitHub, a real line, and install.sh itself.
#
# Usage: installer/tests/test-release-download.sh      exit 0 = every case passed
# Needs: curl, openssl, python3.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

T="$(mktemp -d)"
SRV=""
trap '[[ -z "$SRV" ]] || kill "$SRV" 2>/dev/null || true; rm -rf "$T"' EXIT
fails=0
n=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; [[ -z "${2:-}" ]] || printf '      %s\n' "$2"; fails=$((fails + 1)); }
same() {
  n=$((n + 1))
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "want '$2', have '$3'"; fi
}

cat >"$T/server.py" <<'PY'
import http.server, os, re, socket, ssl, struct, sys, time
T = sys.argv[1]
DATA = open(f"{T}/data", "rb").read()
STEP = 1_000_000
seen = {}

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def status(self, code):
        self.send_response(code); self.send_header("Content-Length", "0"); self.end_headers()
    def reset(self):
        self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        self.connection.close()
    def do_GET(self):
        mode = self.path.split("/")[1]
        m = re.match(r"bytes=(\d+)-", self.headers.get("Range", ""))
        start = int(m[1]) if m else 0
        seen[mode] = n = seen.get(mode, 0) + 1
        with open(f"{T}/log.{mode}", "a") as f: f.write(f"{start}\n")
        self.close_connection = True
        if mode == "missing": return self.status(404)
        if mode == "busy" and n <= 2: return self.status(503)
        if mode == "mute": return time.sleep(30)
        if mode == "norange": start = 0
        if start >= len(DATA): return self.status(416)
        body = DATA[start:]
        self.send_response(206 if start else 200)
        if start: self.send_header("Content-Range", f"bytes {start}-{len(DATA)-1}/{len(DATA)}")
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        if mode in ("good", "busy") or (mode == "norange" and n > 1):
            return self.wfile.write(body)
        if mode == "dead" and n > 1: return time.sleep(30)
        self.wfile.write(body[:STEP]); self.wfile.flush()
        if len(body) <= STEP: return
        time.sleep(.3)
        if mode in ("stall", "dead"): return time.sleep(30)
        self.reset()

class S(http.server.ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, *a): pass

ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(f"{T}/cert.pem", f"{T}/key.pem")
s = S(("127.0.0.1", 0), H)
s.socket = ctx.wrap_socket(s.socket, server_side=True, do_handshake_on_connect=False)
with open(f"{T}/port.new", "w") as f: f.write(str(s.server_address[1]))
os.rename(f"{T}/port.new", f"{T}/port")
s.serve_forever()
PY

head -c 2500000 /dev/urandom >"$T/data"
SUM="$(sha256sum "$T/data" | cut -d' ' -f1)"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=127.0.0.1 \
  -addext subjectAltName=IP:127.0.0.1 -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
python3 -I "$T/server.py" "$T" &
SRV=$!
for _ in {1..50}; do [[ -e "$T/port" ]] && break; sleep .1; done
[[ -e "$T/port" ]] || { echo "HARNESS: the server did not start" >&2; exit 2; }
URL="https://127.0.0.1:$(cat "$T/port")"
export CURL_CA_BUNDLE="$T/cert.pem" NO_PROXY=127.0.0.1 no_proxy=127.0.0.1

die() { echo "ERROR: $1"; exit 1; }
log() { echo "==> $1"; }
# shellcheck source=installer/lib/release.sh
source "$ROOT/installer/lib/release.sh"
# shellcheck disable=SC2034  # read by release.sh
REL_STALL_SECS=2 REL_TRIES=3 REL_WAIT_SECS=0

# get <mode> [partial file]: rel_check in a subshell, as install.sh calls it;
# prints its exit code and the offsets the server was asked for.
get() {
  local rc=0
  rm -f "$T/log.$1"
  (
    set -euo pipefail
    rel_open "$URL/$1" "$T/stage.$1"
    REL_SUM[image]="$SUM"
    [[ -z "${2:-}" ]] || cp "$2" "$REL_DIR/.image.part"
    rel_check image
  ) >"$T/out.$1" 2>&1 || rc=$?
  echo "$rc: $(paste -sd' ' "$T/log.$1")"
}
error() { grep -a '^ERROR' "$T/out.$1" | sed "s|$URL||"; }

# The silent ones take a few seconds each: together.
slow=()
for m in stall mute dead; do get "$m" >"$T/res.$m" & slow+=($!); done
wait "${slow[@]}"

same "a good line: one request" "0: 0" "$(get good)"
same "a reset every 1 MB: continued, not restarted" "0: 0 1000000 2000000" "$(get reset)"
same "silence every 1 MB: ended and continued" "0: 0 1000000 2000000" "$(cat "$T/res.stall")"
same "no answer at all: given up after REL_TRIES" "1: 0 0 0" "$(cat "$T/res.mute")"
same "no answer: the message" \
  "ERROR: Cannot download /mute/image (curl exit 28, HTTP 000, 3 attempts without anything new)." "$(error mute)"
same "dead after 1 MB: REL_TRIES more, all from there" "1: 0 1000000 1000000 1000000" "$(cat "$T/res.dead")"
same "404: refused at once" "1: 0" "$(get missing)"
same "404: the message" "ERROR: Cannot download /missing/image (curl exit 22, HTTP 404)." "$(error missing)"
same "503 twice: tried again" "0: 0 0 0" "$(get busy)"
same "a server that cannot resume: from the start" "0: 0 1000000 0" "$(get norange)"
rm -rf "$T/stage.good"
same "a partial file that is already whole" "0: 2500000" "$(get good "$T/data")"
rm -rf "$T/stage.good"
head -c 1000000 /dev/zero >"$T/bad"
same "a wrong partial file: the checksum refuses" "1: 1000000" "$(get good "$T/bad")"
same "a wrong partial file: the message" 1 "$(error good | grep -c 'does not match the signed SHA256SUMS')"

D=https://github.com/KatMate/katmate-os/releases/download
same "default URL: the archive's tag" "$D/v0.2.0-beta3" "$(rel_tree_url /root/katmate-os-v0.2.0-beta3)"
same "default URL: none for a clone" "" "$(rel_tree_url /home/u/katmate-os)"
same "default URL: none for a branch archive" "" "$(rel_tree_url /root/katmate-os-main)"

echo "$((n - fails))/$n passed"
(( fails == 0 ))
