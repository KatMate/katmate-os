#!/usr/bin/env bash
# KatMate OS — tests for the layer builder's bounded downloads (ADR-043, note
# of 2026-12-30): the network functions of layer-builder/guest.sh and
# katmate-builder-watch. Needs no root, no network and no VM.
#
# The guest's functions are cut out of guest.sh by name and run with stubs for
# chroot and apt-helper, short bounds, and a file as the NIC's byte counter;
# the watch runs from a rewritten copy with stubs for journalctl, systemctl
# and sleep. What this cannot reach: apt, a real stall, and systemd stopping
# the watch with its builder.
#
# Usage: host/tests/test-builder-net.sh      exit 0 = every case passed

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
K="$ROOT/host/usr/lib/katmate"

T="$(mktemp -d)"
export T
trap 'rm -rf "$T"' EXIT
fails=0
n=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; [[ -z "${2:-}" ]] || printf '      %s\n' "$2"; fails=$((fails + 1)); }
# same <name> <want> <have>
same() { n=$((n + 1)); if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "want '$2', have '$3'"; fi; }
# has <name> <pattern> <text>
has() { n=$((n + 1)); if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "no '$2' in: $(tail -n 3 <<<"$3")"; fi; }
die() { echo "HARNESS: $*" >&2; exit 2; }
rw() {
  local f="$1"
  grep -qF -- "$2" "$f" || die "rewrite target absent in $f: $2"
  A="$2" B="$3" perl -0pi -e 's/\Q$ENV{A}\E/$ENV{B}/g' "$f"
}

# --- the guest's functions ---------------------------------------------------------
mkdir -p "$T"/{bin,wbin,web,lib,run/katmate/builder/cu6a}
G="$T/guest-net.sh"
{
  # shellcheck disable=SC2016  # literal source text
  echo 'set -euo pipefail; export PATH="$T/bin:/usr/bin"; rx() { cat "$T/rx"; }; PHASE=start'
  sed -n -e '/^die() /p' -e '/^phase() /p' "$K/layer-builder/guest.sh"
  sed -n '/^NET_WAIT_SECS=/,/^APT_NET=/p' "$K/layer-builder/guest.sh"
  for f in inrelease_ok mirror_missing net_wait bounded kept fetch; do
    grep -qxF "$f() {" "$K/layer-builder/guest.sh" || die "guest.sh has no function $f"
    sed -n "/^$f() {\$/,/^}\$/p" "$K/layer-builder/guest.sh"
  done
  echo 'SOURCES=("http://deb.debian.org/debian trixie" "http://security.debian.org/debian-security trixie-security")'
} >"$G"
rw "$G" /usr/lib/apt/apt-helper apt-helper
rw "$G" /tmp/ "$T/"
rw "$G" /run/kmb/ "$T/"
rw "$G" STALL_SECS=60 STALL_SECS=2
rw "$G" TRIES_MAX=60 TRIES_MAX=12
rw "$G" 'sleep 5' 'sleep 0.3'
rw "$G" 'sleep 2' 'sleep 0.1'
g() { bash -c 'source "$1"; shift; "$@"' _ "$G" "$@" 2>&1; }

cat >"$T/bin/chroot" <<'EOS'
#!/bin/bash
shift
exec "$@"
EOS
# apt-helper: the answer is web/<suite>, after web/fails failures.
cat >"$T/bin/apt-helper" <<'EOS'
#!/bin/bash
url="${*: -2:1}"; out="${*: -1}"
left="$(cat "$T/web/fails" 2>/dev/null || echo 0)"
if (( left > 0 )); then
  echo $((left - 1)) >"$T/web/fails"
  echo "E: Failed to fetch $url  Temporary failure resolving 'deb.debian.org'"; exit 100
fi
suite="${url%/InRelease}"; cp "$T/web/${suite##*/}" "$out"
EOS
chmod +x "$T/bin/"*
inrelease() { printf -- '-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA256\n\nOrigin: %s\nCodename: %s\n-----BEGIN PGP SIGNATURE-----\nabc\n-----END PGP SIGNATURE-----\n' "$1" "$2"; }
web() { inrelease Debian trixie >"$T/web/trixie"; inrelease Debian trixie-security >"$T/web/trixie-security"; rm -f "$T/web/fails"; echo 0 >"$T/rx"; }

web
ok() { if g inrelease_ok "$1" "$2" >/dev/null; then echo yes; else echo no; fi; }
printf '<html><body>Log in to the network. Origin: Debian</body></html>\n' >"$T/portal"
head -n 6 "$T/web/trixie" >"$T/cut"
inrelease Ubuntu trixie >"$T/other"
same "InRelease: Debian's own is taken" yes "$(ok "$T/web/trixie" trixie)"
same "InRelease: another suite's is not" no "$(ok "$T/web/trixie-security" trixie)"
same "InRelease: a portal's page is not" no "$(ok "$T/portal" trixie)"
same "InRelease: a cut one is not" no "$(ok "$T/cut" trixie)"
same "InRelease: another origin's is not" no "$(ok "$T/other" trixie)"
: >"$T/empty"
same "InRelease: an empty one is not" no "$(ok "$T/empty" trixie)"

same "mirrors: both answer" "" "$(g mirror_missing)"
cp "$T/portal" "$T/web/trixie-security"
same "mirrors: the second source is a portal" \
  "http://security.debian.org/debian-security: the answer is not the InRelease of trixie-security (a captive portal?)" "$(g mirror_missing)"

web
echo 3 >"$T/web/fails"
out="$(g net_wait)"
has "net_wait: goes on when the mirrors answer" "KMB-NET-WAIT ok after" "$out"
same "net_wait: the same reason is printed once" 1 "$(grep -c "Temporary failure resolving" <<<"$out")"
same "net_wait: its phase is net-wait" "KMB-PHASE net-wait" "$(head -n 1 <<<"$out" | cut -d' ' -f1,2)"
echo 1000 >"$T/web/fails"
rc=0; out="$(bash -c 'source "$1"; NET_WAIT_SECS=1; net_wait' _ "$G" 2>&1)" || rc=$?
same "net_wait: gives up at its bound" 1 "$rc"
has "net_wait: and says why" "ERROR: no mirror within 1 s: http://deb.debian.org/debian: E: Failed to fetch" "$out"

web
rc=0; out="$(g bounded bash -c 'printf "one\ntwo"; exit 7')" || rc=$?
same "bounded: the command's output and exit status" "7|one|two" "$rc|$(paste -sd '|' <<<"$out")"
t0=$SECONDS; rc=0
out="$(g bounded bash -c 'trap "" TERM; sleep 98765 & echo started; wait; wait')" || rc=$?
has "bounded: a standing download is ended" "KMB-STALL 0 bytes in 2 s: attempt ended" "$out"
same "bounded: with a failure, soon, and its whole group" "137|yes|0" "$rc|$( ((SECONDS - t0 < 8)) && echo yes)|$(pgrep -cxf 'sleep 98765' || true)"
# Moving, slowly but above the floor: not ended.
rc=0; out="$(g bounded bash -c 'for i in 1 2 3 4 5; do echo $((i * 300000)) >"$T/rx"; sleep 1; done; echo whole')" || rc=$?
same "bounded: a moving download is left alone" "0|whole" "$rc|$out"

web
# flaky <n> [<k>]: fails until attempt n; up to attempt k each one adds to a
# partial file.
cat >"$T/bin/flaky" <<'EOS'
#!/bin/bash
c="$(cat "$T/count" 2>/dev/null || echo 0)"; echo $((c + 1)) >"$T/count"
(( c >= ${2:-0} )) || printf 12345 >>"$T/var/cache/apt/archives/partial/a.deb"
echo "try $((c + 1))"; (( c + 1 >= $1 )) || exit 100
EOS
aptdirs() { rm -rf "${T:?}/var" "$T/count"; mkdir -p "$T"/var/{lib/apt/lists,cache/apt/archives}/partial; }
aptdirs
chmod +x "$T/bin/flaky"
rc=0; out="$(g fetch apt-download flaky 3)" || rc=$?
same "fetch: the third attempt succeeds" "0|KMB-TRY apt-download 3 rc=0 kept=0 new=0 idle=3/5" "$rc|$(tail -n 1 <<<"$out")"
same "fetch: the mirrors are asked before each attempt" "net-wait apt-download net-wait apt-download net-wait apt-download" \
  "$(sed -n 's/^KMB-PHASE \([a-z-]*\) .*/\1/p' <<<"$out" | paste -sd ' ')"
aptdirs
rc=0; out="$(g fetch apt-download flaky 99)" || rc=$?
same "fetch: gives up after five that kept nothing, with the command's status" "100|5" "$rc|$(cat "$T/count")"
has "fetch: and says so" "ERROR: apt-download given up after 5 attempts, the last 5 without anything new" "$out"
aptdirs
rc=0; out="$(g fetch apt-download flaky 9 8)" || rc=$?
same "fetch: attempts that advance a partial file do not count" "0|9|KMB-TRY apt-download 8 rc=100 kept=40 new=5 idle=0/5" \
  "$rc|$(cat "$T/count")|$(grep 'apt-download 8 ' <<<"$out")"
aptdirs
rc=0; out="$(g fetch apt-download flaky 99 4)" || rc=$?
same "fetch: five in a row without anything new end it" "100|9" "$rc|$(cat "$T/count")"
aptdirs
rc=0; out="$(g fetch apt-download flaky 99 99)" || rc=$?
same "fetch: the total cap holds against endless small steps" "100|12" "$rc|$(cat "$T/count")"
# The mirrors go away, before any download or after a part of one. The guest's
# exit trap reports the last phase entered.
printf '#!/bin/bash\necho 1000 >"$T/web/fails"; exit "$1"\n' >"$T/bin/part"
chmod +x "$T/bin/part"
gone() { # gone <mirror failures at the start> <commands>: "<rc>|<last phase>|<attempts>"
  local out rc=0
  aptdirs
  echo "$1" >"$T/web/fails"
  out="$(bash -c 'source "$1"; NET_WAIT_SECS=1; eval "$2"' _ "$G" "$2" 2>&1)" || rc=$?
  printf '%s|%s|%s' "$rc" "$(sed -n 's/^KMB-PHASE \([a-z-]*\) .*/\1/p' <<<"$out" | tail -n 1)" "$(grep -c '^KMB-TRY' <<<"$out" || true)"
}
same "fetch: no mirror before any download is net-wait's failure" "1|net-wait|0" "$(gone 1000 'fetch apt-update true')"
same "fetch: no mirror after an attempt is the download's" "1|apt-download|1" "$(gone 0 'fetch apt-download part 100')"
same "fetch: no mirror between the indexes and the packages, too" "1|apt-download|1" \
  "$(gone 0 'fetch apt-update part 0; fetch apt-download true')"
web
aptdirs
echo 0123456789 >"$T/var/cache/apt/archives/b.deb"; echo 01234 >"$T/var/lib/apt/lists/partial/x"
echo 0123456789 >"$T/var/lib/apt/lists/partial/x.FAILED"; touch "$T/var/lib/apt/lists/lock"
same "kept: finished and partial files, not refused ones" 17 "$(g kept)"

# --- katmate-builder-watch ------------------------------------------------------------
W="$T/lib/katmate-builder-watch"
cp "$K/katmate-lib.sh" "$K/katmate-builder-watch" "$T/lib/"
rw "$T/lib/katmate-lib.sh" 'KM_RUN_DIR="/run/katmate"' "KM_RUN_DIR=\"$T/run/katmate\""
rw "$W" 'source /usr/lib/katmate/katmate-lib.sh' "source $T/lib/katmate-lib.sh"
rw "$W" 'export PATH=/usr/bin' "export PATH=$T/wbin:/usr/bin"
rw "$W" '(( EUID == 0 ))' '(( 1 ))'
ID=0123456789abcdef0123456789abcdef
S="$T/run/katmate/builder/cu6a"
# sleep counts the polls and ends the watch after `polls`; journalctl gives
# what the function `at <poll>` in the scenario prints.
cat >"$T/wbin/sleep" <<'EOS'
#!/bin/bash
p=$(( $(cat "$T/poll") + 1 )); echo "$p" >"$T/poll"
(( p <= $(cat "$T/polls") ))
EOS
cat >"$T/wbin/journalctl" <<'EOS'
#!/bin/bash
[[ ! -f "$T/journal-fails" ]] || exit 1
source "$T/scenario"; at "$(cat "$T/poll")"
EOS
cat >"$T/wbin/systemctl" <<'EOS'
#!/bin/bash
if [[ "$1" == show ]]; then cat "$T/unit-id"; else echo "$*" >>"$T/stops"; fi
EOS
chmod +x "$T/wbin/"*
# watch <polls> <scenario>: "<rc>|<polls taken>|<stop call>|<stalled>"
watch() {
  rm -f "$T/stops" "$S/stalled"
  echo 0 >"$T/poll"; echo "$1" >"$T/polls"; echo "$2" >"$T/scenario"
  echo "$ID" >"$T/unit-id"; echo "INVOCATION_ID=$ID" >"$S/state"
  local rc=0
  "$W" cu6a >"$T/watch.out" 2>&1 || rc=$?
  printf '%s|%s|%s|%s' "$rc" "$(cat "$T/poll")" "$(cat "$T/stops" 2>/dev/null)" "$(cat "$S/stalled" 2>/dev/null)"
}
STOP='--no-block stop katmate-builder@cu6a.service'
# shellcheck disable=SC2016  # the scenarios are read by the stub
{
same "watch: a byte count that stands still" "0|33|$STOP|no progress for 300 s in apt-download" \
  "$(watch 60 'at() { if (( $1 == 1 )); then echo "KMB-PHASE apt-download 1"; elif (( $1 % 3 == 0 )); then echo "KMB-RX 3463"; fi; }')"
same "watch: a guest that says nothing any more" "0|31|$STOP|no progress for 300 s in apt-update" \
  "$(watch 60 'at() { if (( $1 == 1 )); then echo "KMB-PHASE apt-update 1"; fi; }')"
same "watch: net-wait has the longer bound" "0|43|$STOP|no progress for 420 s in net-wait" \
  "$(watch 60 'at() { if (( $1 == 1 )); then echo "KMB-PHASE net-wait 1"; fi; }')"
same "watch: a count that moves is left alone" "0|101||" \
  "$(watch 100 'at() { if (( $1 == 1 )); then echo "KMB-PHASE apt-download 1"; elif (( $1 % 3 == 0 )); then echo "KMB-RX $1"; fi; }')"
same "watch: other phases have no bound here" "0|101||" \
  "$(watch 100 'at() { if (( $1 == 1 )); then echo "KMB-PHASE apt-download 1"; echo "KMB-PHASE apt-install 2"; fi; }')"
same "watch: a new attempt starts the count again" "0|56|$STOP|no progress for 300 s in apt-download" \
  "$(watch 90 'at() { if (( $1 == 1 )); then echo "KMB-PHASE apt-download 1"; elif (( $1 == 25 )); then echo "KMB-PHASE net-wait 1"; elif (( $1 == 26 )); then echo "KMB-PHASE apt-download 1"; fi; }')"
touch "$T/journal-fails"
same "watch: an unreadable journal ends the watch, not the build" "1|1||" "$(watch 60 'at() { :; }')"
}
rm "$T/journal-fails"
echo "$ID" >"$T/unit-id"; echo "INVOCATION_ID=ffffffffffffffffffffffffffffffff" >"$S/state"
rc=0; out="$("$W" cu6a 2>&1)" || rc=$?
same "watch: another invocation's record is refused" 1 "$rc"
has "watch: and it says so" "this build is not watched" "$out"

echo "$((n - fails))/$n passed"
(( fails == 0 ))
