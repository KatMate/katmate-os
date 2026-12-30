#!/usr/bin/env bash
# KatMate OS — tests for the layer builder's host helpers (ADR-043 §1–§3, cu6):
# katmate-builder-prepare (with --check) and katmate-builder-finish, and the
# canonical manifest form in katmate-lib.sh. Needs no root, no LVM and no VM.
#
# The helpers run from copies whose path constants and uid guards are
# rewritten to a fixture tree, as in test-layer-run.sh; every rewrite must
# match, or the harness stops. katmate-generate-env --faces runs for real. LVM,
# systemctl, journalctl, ping-client and katmate-alloc are stubs that record
# their calls; the allocator's hold and unhold are tested by cargo test
# (agent/). What this cannot reach: QEMU, the guest program (it runs as PID 1
# in the builder), the unit's ExecStopPost= timing, and real LVM.
#
# Usage: host/tests/test-builder.sh      exit 0 = every case passed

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

# expect_ok <name> <pattern|""> <cmd...>: exit 0, and the output matches.
expect_ok() {
  local name="$1" pat="$2" out; shift 2; n=$((n + 1))
  if out="$( ("$@") 2>&1 )" && [[ -z "$pat" || "$out" == *"$pat"* ]]; then
    pass "$name"
  else
    fail "$name" "$(tail -n 3 <<<"$out")"
  fi
}

# expect_fail <name> <code> <pattern> <cmd...>: that exit code and the message.
expect_fail() {
  local name="$1" code="$2" pat="$3" out rc; shift 3; n=$((n + 1))
  rc=0; out="$( ("$@") 2>&1 )" || rc=$?
  if [[ "$rc" == "$code" && "$out" == *"$pat"* ]]; then
    pass "$name"
  else
    fail "$name" "rc=$rc: $(tail -n 3 <<<"$out")"
  fi
}

# check <name> <command...>: the command succeeds.
check() {
  local name="$1"; shift; n=$((n + 1))
  if "$@"; then pass "$name"; else fail "$name"; fi
}

die() { echo "HARNESS: $*" >&2; exit 2; }

# rw <file> <from> <to>: literal replacement that must match at least once.
rw() {
  local f="$1"
  grep -qF -- "$2" "$f" || die "rewrite target absent in $f: $2"
  A="$2" B="$3" perl -0pi -e 's/\Q$ENV{A}\E/$ENV{B}/g' "$f"
  ! grep -qF -- "$2" "$f" || die "rewrite left a match in $f: $2"
}

# --- the fixture tree --------------------------------------------------------------
mkdir -p "$T"/{lib/layer-builder,bin,etc/katmate/vm,etc/katmate/layer,usr/lib/katmate/layer,var/lib/katmate/kernels,units,dev,fail}
cp "$K/katmate-lib.sh" "$K/katmate-generate-env" "$K/katmate-builder-prepare" "$K/katmate-builder-finish" "$T/lib/"
cp "$K/layer-builder/guest.sh" "$T/lib/layer-builder/"
chmod 0644 "$T/lib/layer-builder/guest.sh"

rw "$T/lib/katmate-lib.sh" 'KM_ETC_VM="/etc/katmate/vm"' "KM_ETC_VM=\"$T/etc/katmate/vm\""
rw "$T/lib/katmate-lib.sh" 'KM_STATE_DIR="/var/lib/katmate"' "KM_STATE_DIR=\"$T/var/lib/katmate\""
rw "$T/lib/katmate-lib.sh" 'KM_RUN_DIR="/run/katmate"' "KM_RUN_DIR=\"$T/run/katmate\""
rw "$T/lib/katmate-lib.sh" 'KM_LAYER_T3_DIR="/usr/lib/katmate/layer"' "KM_LAYER_T3_DIR=\"$T/usr/lib/katmate/layer\""
rw "$T/lib/katmate-lib.sh" 'KM_LAYER_T1_DIR="/etc/katmate/layer"' "KM_LAYER_T1_DIR=\"$T/etc/katmate/layer\""
for f in katmate-generate-env katmate-builder-prepare katmate-builder-finish; do
  rw "$T/lib/$f" 'source /usr/lib/katmate/katmate-lib.sh' "source $T/lib/katmate-lib.sh"
done
for f in katmate-builder-prepare katmate-builder-finish; do
  rw "$T/lib/$f" 'export PATH=/usr/bin LC_ALL=C' "export PATH=$T/bin:/usr/bin LC_ALL=C"
  rw "$T/lib/$f" '(( EUID == 0 ))' '(( 1 ))'
  rw "$T/lib/$f" 'LIB=/usr/lib/katmate' "LIB=$T/lib"
  rw "$T/lib/$f" 'LOG_ROOT=/var/log/katmate/builder' "LOG_ROOT=$T/log/katmate/builder"
done
P="$T/lib/katmate-builder-prepare"
F="$T/lib/katmate-builder-finish"
rw "$P" 'install -d -m 0700 /var/log/katmate "$LOG_ROOT"' "install -d -m 0700 $T/log/katmate \"\$LOG_ROOT\""
# The fixture's files are not root's; the mode half of the check stays.
rw "$P" '=~ ^0\ [0-7]*' '=~ ^[0-9]+\ [0-7]*'
rw "$P" '[[ -b "/dev/$FOUNDATION_LV" ]]' "[[ -e \"$T/dev/\$FOUNDATION_LV\" ]]"
rw "$P" '[[ -b "/dev/$VG/$TARGET_LV" ]]' "[[ -e \"$T/dev/\$VG/\$TARGET_LV\" ]]"

# --- stubs -----------------------------------------------------------------------------
stub() { printf '#!/usr/bin/env bash\necho "%s $*" >>"$T/calls"\n%s\n' "$2" "$3" >"$1"; chmod 0755 "$1"; }
stub "$T/bin/lvs" lvs '
case "$*" in
"--noheadings -o lv_name "*) [[ ! -e "$T/fail/lvs" ]] || exit 5; sed "s/^/  /" "$T/lvs" ;;
"--noheadings -o data_percent "*) echo "  12.34" ;;
"--noheadings -o lv_attr "*) echo "  Vri---tz-k" ;;
*) exit 9 ;;
esac'
stub "$T/bin/lvcreate" lvcreate '
[[ ! -e "$T/fail/lvcreate" ]] || exit 5
[[ "$1 $2" == "-s --name" ]] || exit 9
echo "$3" >>"$T/lvs"'
stub "$T/bin/lvchange" lvchange '
case "$1" in
-K) mkdir -p "$(dirname "$T/dev/$3")"; touch "$T/dev/$3" ;;
-an) [[ ! -e "$T/fail/lvchange-an" ]] || exit 5 ;;
--permission) [[ ! -e "$T/fail/lvchange-r" ]] || exit 5 ;;
*) exit 9 ;;
esac'
stub "$T/bin/lvremove" lvremove '
[[ ! -e "$T/fail/lvremove" ]] || exit 5
grep -qx "${1#*/}" "$T/lvs" || exit 5
sed -i "/^${1#*/}\$/d" "$T/lvs"'
stub "$T/bin/systemctl" systemctl '
[[ "$1" == is-active ]] || exit 9
if [[ -f "$T/units/$2" ]]; then cat "$T/units/$2"; else echo inactive; exit 3; fi'
stub "$T/bin/journalctl" journalctl '
[[ "$1" != --sync ]] || exit 0
case "$*" in
*SYSLOG_IDENTIFIER=qemu-system-x86_64*) cat "$T/console.in" ;;
*) cat "$T/journal.in" ;;
esac'
stub "$T/lib/ping-client" ping-client '
[[ ! -e "$T/fail/$1" ]] || { echo "ERR $1 injected" >&2; exit 1; }
echo OK'
# katmate-alloc slot hold|unhold, on the fixture's owner file (the real logic
# is agent/crates/katmate-alloc's, under cargo test).
stub "$T/lib/katmate-alloc" katmate-alloc '
o="$T/run/katmate/link/$3/$4/owner"
want="$(printf "KATMATE_OWNER_VERSION=1\nINSTANCE=%s\nLINK_ID=%s" "$5" "$6")"
case "$1 $2" in
"slot hold")
  if [[ -e "$o" ]]; then
    echo "[katmate-alloc] FATAL: slot $4 is held by $(sed -n "s/^INSTANCE=//p" "$o") with LINK_ID $(sed -n "s/^LINK_ID=//p" "$o"); not held for $5" >&2; exit 1
  fi
  printf "%s\n" "$want" >"$o"; echo "held $4 $6 $5" ;;
"slot unhold")
  [[ "$(cat "$o" 2>/dev/null)" == "$want" ]] || { echo "[katmate-alloc] FATAL: slot $4 not released" >&2; exit 1; }
  rm -f "$o"; echo "released $4" ;;
*) exit 2 ;;
esac'

# --- T1, T2, T3, the slot pool -------------------------------------------------------
printf 'class = "sys"\ncid = 3\nmanifest = "netvm"\nmem = "1G"\nvcpus = 1\nnic = "uplink0"\nprovides_network = true\n' >"$T/etc/katmate/vm/netvm.toml"
printf 'KATMATE_META_VERSION=1\nWAYPIPE_TAG=v0.11.0\nKERNEL_VERSION=6.12.87\nBUILD_DATE=2026-10-23T17:45:41Z\nFOUNDATION_LV=vg0/vm_tpl_foundation\n' >"$T/var/lib/katmate/foundation.meta"
printf 'kernel\n' >"$T/var/lib/katmate/kernels/vmlinuz-katmate-microvm-amd64-6.12.87"
cp "$ROOT"/manifests/*.toml "$T/usr/lib/katmate/layer/"
printf '# a T1 layer\nkind = "debian-manifest"   # the one kind\npackages = [ "foot",\t"pcmanfm" ]\r\nrun = ["foot"]\n' >"$T/etc/katmate/layer/cu6a.toml"
printf 'kind = "debian-manifest"\npackages = ["foot"]\nrun = ["foot"]\n' >"$T/etc/katmate/layer/cu6d.toml"
mkdir -p "$T/run/katmate/link/netvm/06"
python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/run/katmate/link/netvm/06/netvm"
printf 'active\n' >"$T/units/katmate-sys-driver@netvm.service"

ID=0123456789abcdef0123456789abcdef
OWNER="$T/run/katmate/link/netvm/06/owner"
STATE="$T/run/katmate/builder/cu6a"

reset() {
  rm -rf "${T:?}/run/katmate/builder" "${T:?}/log" "${T:?}/var/lib/katmate/"app-*.meta "${T:?}/fail/"* "${T:?}/dev/"* "$OWNER" "${T:?}/calls"
  rm -f "$T/run/katmate/link/netvm/06/appvm"
  printf 'vm_tpl_foundation\nvm_app_web\n' >"$T/lvs"
  : >"$T/calls"
}
prep() { INVOCATION_ID="$ID" "$P" "$@"; }
# finish <SERVICE_RESULT> <EXIT_CODE> <EXIT_STATUS> [layer]
finish() { INVOCATION_ID="$ID" SERVICE_RESULT="$1" EXIT_CODE="$2" EXIT_STATUS="$3" "$F" "${4:-cu6a}"; }
calls() { cat "$T/calls"; }
called() { grep -q -- "$1" "$T/calls"; }
logdir() { sed -n 's/^LOG_DIR=//p' "$STATE/state"; }
console() {
  printf '[    0.17] devtmpfs: initialized\r\n[    3.09] devtmpfs: mounted\r\n[    3.13] Run /usr/bin/bash as init process\r\n'
  printf 'KMB-PHASE pid1 1.0\r\nKMB-PKG foot 1.21.0-2 ii \r\n%b' "$1"
}
# recompute <file>: katmate-lib.sh's documented coreutils pipeline.
recompute() { ( export LC_ALL=C; cut -d'#' -f1 "$1" | tr -d '[:blank:]\r\v\f"' | tr -d '\133\135' | tr ',' ' ' | sort | tail -n 3 ); }
# emit <file>: the parser and the canonical emitter, as the preparation runs them.
emit() {
  # shellcheck disable=SC2034  # read by katmate-lib.sh
  ( export LC_ALL=C; KM_PROG=test-builder
    # shellcheck disable=SC1091  # the fixture's rewritten copy
    source "$T/lib/katmate-lib.sh"
    km_manifest_parse "$1" && km_manifest_canonical )
}
printf 'journal line\n' >"$T/journal.in"

# --- --check ----------------------------------------------------------------------------
reset
expect_ok "check: a T1 layer may be built" "layer 'cu6a': may be built (T1, vg0/vm_app_cu6a absent, no meta)" prep --check cu6a
check "check: writes nothing" test ! -e "$T/run/katmate/builder" -a ! -e "$T/log"
cp "$T/usr/lib/katmate/layer/web.toml" "$T/etc/katmate/layer/web.toml"
expect_fail "check: a T1 name equal to a T3 one is refused at parse" 1 "is a release name" prep --check web
rm "$T/etc/katmate/layer/web.toml"
expect_fail "check: an LV without a meta is refused" 1 "vg0/vm_app_web exists already, and layer 'web' has no meta: an LV without a meta is not a built layer, and nothing is built over it." prep --check web
printf 'kind = "debian-manifest"\npackages = ["Foot"]\nrun = ["foot"]\n' >"$T/etc/katmate/layer/cu6x.toml"
expect_fail "check: an invalid package name is refused" 1 "'packages' entry 'Foot' does not match" prep --check cu6x
printf 'x\n' >"$T/var/lib/katmate/app-cu6a.meta"
expect_fail "check: an existing meta is refused, naming --rebuild" 1 "has a meta already: $T/var/lib/katmate/app-cu6a.meta. Rebuild it with: katmate-vm build --rebuild cu6a" prep --check cu6a
rm "$T/var/lib/katmate/app-cu6a.meta"
touch "$T/fail/lvs"
expect_fail "check: a failing lvs is not 'absent'" 1 "lvs vg0 failed" prep --check cu6a
rm "$T/fail/lvs"
expect_fail "check: a bad layer name is refused before any path" 1 "does not match" prep --check ../x
expect_fail "check: no manifest" 1 "no manifest for layer 'cu6q'" prep --check cu6q
expect_fail "usage" 2 "USAGE" "$P"
expect_fail "prepare outside its unit is refused" 1 "is not a systemd invocation id" env -u INVOCATION_ID "$P" cu6a
check "check: still nothing written" test ! -e "$T/run/katmate/builder" -a ! -e "$T/log"

# --- canonical form ------------------------------------------------------------------------
want_canon="$(printf 'kind=debian-manifest\npackages=foot pcmanfm\nrun=foot\n' | sha256sum | cut -d' ' -f1)"
check "canonical: the coreutils recompute of the T1 file is the expected form" \
  test "$(recompute "$T/etc/katmate/layer/cu6a.toml" | sha256sum | cut -d' ' -f1)" == "$want_canon"

# --- the grammar: refused, or accepted with emit = recompute (cu6 H2, H2b rulings) ---
GD="$T/grammar"
mkdir -p "$GD"
H='kind = "debian-manifest"'
# gfile <name> <content, printf %b escapes>: the file's path on stdout.
gfile() { printf '%b' "$2" >"$GD/$1.toml"; printf '%s' "$GD/$1.toml"; }
refused() { expect_fail "grammar: refused: $1" 1 "$2" emit "$(gfile "$1" "$3")"; }
refused multi-line-array    "'packages' opens an array that does not close on this line" "$H\npackages = [\"foot\",\n  \"pcmanfm\"]\nrun = [\"foot\"]\n"
refused trailing-comma      "'packages' ends with a comma"                    "$H\npackages = [\"foot\", \"pcmanfm\",]\nrun = [\"foot\"]\n"
refused empty-packages      "'packages' is empty"                             "$H\npackages = []\nrun = [\"foot\"]\n"
refused empty-run           "'run' is empty"                                  "$H\npackages = [\"foot\"]\nrun = [ ]\n"
refused unknown-key         "unknown key 'extra'"                             "$H\npackages = [\"foot\"]\nrun = [\"foot\"]\nextra = \"x\"\n"
refused duplicate-key       "duplicate key 'run'"                             "$H\npackages = [\"foot\"]\nrun = [\"foot\"]\nrun = [\"foot\"]\n"
refused no-value-kind       "'kind' must be a \"string\""                     "kind =\npackages = [\"foot\"]\nrun = [\"foot\"]\n"
refused no-value-packages   "'packages' must be an array of strings"          "$H\npackages =\nrun = [\"foot\"]\n"
refused no-equals           "not a 'key = value' line: run"                   "$H\npackages = [\"foot\"]\nrun\n"
refused empty-string-kind   "'kind' is empty"                                 "kind = \"\"\npackages = [\"foot\"]\nrun = [\"foot\"]\n"
refused nul-in-value        "contains a NUL byte: a manifest is text"         "kind = \"debian-ma\\0nifest\"\npackages = [\"foot\"]\nrun = [\"foot\"]\n"
refused nul-after-value     "contains a NUL byte: a manifest is text"         "$H\npackages = [\"foot\"]\\0\nrun = [\"foot\"]\n"
# The NUL fixtures really hold a NUL (the refusal is not a mistyped file's).
check "grammar: the NUL fixtures hold one NUL byte each" test "$(cat "$GD/nul-in-value.toml" "$GD/nul-after-value.toml" | tr -cd '\000' | wc -c)" == 2

# accepted <name> <want sha256|""> <content>: emit and recompute agree, and
# with a want, both are that identity.
accepted() {
  local f e r; n=$((n + 1))
  f="$(gfile "$1" "$3")"
  e="$(emit "$f" 2>&1 | sha256sum | cut -d' ' -f1)"
  r="$(recompute "$f" | sha256sum | cut -d' ' -f1)"
  if [[ "$e" == "$r" && ( -z "$2" || "$e" == "$2" ) ]]; then
    pass "grammar: accepted, emit = recompute: $1"
  else
    fail "grammar: accepted, emit = recompute: $1" "emit $e recompute $r want ${2:-any}: $(emit "$f" 2>&1 | tail -n 1)"
  fi
}
accepted comments          "$want_canon" "# a layer\n$H\n# packages\npackages = [\"foot\", \"pcmanfm\"]\nrun = [\"foot\"]   # what it runs\n"
accepted blank-tabs-crlf   "$want_canon" "\n\n  kind=\"debian-manifest\"   # x # y\n\tpackages=[ \"foot\" ,\"pcmanfm\" ]#z\r\nrun   =   [\"foot\"]"
accepted reversed-keys     "$want_canon" "run = [\"foot\"]\r\n# comment ] \" , [\r\npackages = [\"foot\", \"pcmanfm\"]\r\nkind = \"debian-manifest\"\r\n\r\n"
accepted utf8-comments     "$want_canon" "# Slovenščina: čšž — «quotes» ünïcode\n$H # kind — ✓\npackages = [\"foot\", \"pcmanfm\"] # ¶\nrun = [\"foot\"]\n"
accepted vt-ff-mid-cr      "$want_canon" "kind\v=\f\"debian-manifest\"\r # x\npackages =\v[\"foot\",\f\"pcmanfm\"]\nrun = [\"foot\"]\n"
accepted run-changed       ""            "$H\npackages = [\"foot\", \"pcmanfm\"]\nrun = [\"foot\", \"pcmanfm\"]\n"
check "grammar: a change to run changes the identity" test "$(emit "$GD/run-changed.toml" | sha256sum | cut -d' ' -f1)" != "$want_canon"

# --- prepare: the path to QEMU ---------------------------------------------------------------
reset
expect_ok "prepare: cu6a prepared" "prepared: vg0/vm_app_cu6a on slot 06 (10.100.1.22)" prep cu6a
rec="$(cat "$STATE/state")"
check "prepare: the record lists every step" test "$(cut -d= -f1 <<<"$rec" | tr '\n' ' ')" == "INVOCATION_ID LOG_DIR TARGET NETVM_CID HELD SNAPSHOT NETCFG PREP_DONE "
check "prepare: HELD is this run's holder" grep -qx 'HELD=builder_cu6a 206' "$STATE/state"
check "prepare: slot 06's owner is builder_cu6a, LINK_ID 206" test "$(cat "$OWNER")" == "$(printf 'KATMATE_OWNER_VERSION=1\nINSTANCE=builder_cu6a\nLINK_ID=206')"
order="$(grep -oE '^(katmate-alloc slot hold|lvcreate|ping-client netcfg-add)' "$T/calls" | tr '\n' '|')"
check "prepare: hold, then snapshot, then NETCFG ADD (ruling R2)" test "$order" == "katmate-alloc slot hold|lvcreate|ping-client netcfg-add|"
check "prepare: the foundation is activated before the snapshot" test "$(grep -nE '^lvchange -K -ay vg0/vm_tpl_foundation|^lvcreate' "$T/calls" | cut -d: -f2 | cut -c1-8 | tr '\n' ' ')" == "lvchange lvcreate "
check "prepare: NETCFG ADD 206 with slot 06's faces" grep -qx 'ping-client netcfg-add 3 206 52:54:01:00:00:06 10.100.1.22 100' "$T/calls"
check "prepare: data disk members" test "$(tar -tf "$STATE/data.img" | tr '\n' ' ')" == "VERSION manifest "
check "prepare: data disk VERSION 2" test "$(tar -xOf "$STATE/data.img" VERSION)" == 2
check "prepare: manifest member is the canonical form" test "$(tar -xOf "$STATE/data.img" manifest | sha256sum | cut -d' ' -f1)" == "$want_canon"
check "prepare: MANIFEST_SHA256 equals the coreutils recompute of the file" grep -qx "MANIFEST_SHA256=$want_canon" "$STATE/meta.draft"
check "prepare: the meta draft carries the eleven host-input keys" test "$(cut -d= -f1 "$STATE/meta.draft" | tr '\n' ' ')" == "KATMATE_META_VERSION APP_TYPE APP_LV APP_ROOTFSTYPE BASE_LV BASE_BUILT KERNEL_VERSION KIND RUN MANIFEST_SHA256 BUILT_BY "
check "prepare: RUN and BASE_BUILT from the manifest and foundation.meta" grep -qx 'RUN=foot' "$STATE/meta.draft"
check "prepare: BASE_BUILT is the foundation's BUILD_DATE" grep -qx 'BASE_BUILT=2026-10-23T17:45:41Z' "$STATE/meta.draft"
check "prepare: the projection has exactly five keys" test "$(cut -d= -f1 "$STATE/env" | tr '\n' ' ')" == "KM_KERNEL KM_FOUNDATION_DEV KM_TARGET_DEV KM_GUEST_ADDR KM_MAC "
check "prepare: projection values" grep -qx 'KM_TARGET_DEV=/dev/vg0/vm_app_cu6a' "$STATE/env"
check "prepare: the builder MAC is derived from builder_cu6a" grep -qx "KM_MAC=52:54:00:$(printf builder_cu6a | sha256sum | cut -c1-6 | sed 's/../&:/g; s/:$//')" "$STATE/env"
cs="$(stat -c %s "$STATE/code.img")"
check "prepare: the code disk is whole sectors" test $((cs % 512)) == 0
check "prepare: the code disk begins with guest.sh" cmp -s -n "$(stat -c %s "$T/lib/layer-builder/guest.sh")" "$STATE/code.img" "$T/lib/layer-builder/guest.sh"
check "prepare: disks are 0444, the state and log directories 0700" test "$(stat -c %a "$STATE/code.img" "$STATE/data.img" "$STATE" "$(logdir)" | tr '\n' ' ')" == "444 444 700 700 "
check "prepare: the log directory is under builder/cu6a/" test "$(dirname "$(logdir)")" == "$T/log/katmate/builder/cu6a"

# --- finish: success ---------------------------------------------------------------------------
console 'KMB-RESULT OK\r\n' >"$T/console.in"
touch "$T/run/katmate/link/netvm/06/appvm"
: >"$T/calls"
expect_ok "finish: success" "result: OK" finish success exited 0
L="$(logdir)"
check "finish: result file is OK" test "$(cat "$L/result")" == OK
check "finish: NETCFG REMOVE 206, unhold, then deactivate and freeze" test "$(grep -oE '^(ping-client netcfg-remove 3 206|katmate-alloc slot unhold netvm 06 builder_cu6a 206|lvchange -an vg0/vm_app_cu6a|lvchange --permission r vg0/vm_app_cu6a)' "$T/calls" | tr '\n' '|')" \
  == "ping-client netcfg-remove 3 206|katmate-alloc slot unhold netvm 06 builder_cu6a 206|lvchange -an vg0/vm_app_cu6a|lvchange --permission r vg0/vm_app_cu6a|"
check "finish: slot 06 free and the appvm node gone" test ! -e "$OWNER" -a ! -e "$T/run/katmate/link/netvm/06/appvm"
M="$T/var/lib/katmate/app-cu6a.meta"
check "finish: meta = draft + APP_BUILT, 0644" test "$(head -n 11 "$M")" == "$(cat "$STATE/meta.draft")" -a "$(sed -n '12s/=.*//p' "$M")" == APP_BUILT -a "$(stat -c %a "$M")" == 644 -a "$(wc -l <"$M")" == 12
check "finish: the meta's temporary file is gone" test -z "$(find "$T/var/lib/katmate" -maxdepth 1 -name '.app-*')"
check "finish: console captured without CR" test "$(tr -cd '\r' <"$L/console.log" | wc -c)" == 0 -a -s "$L/console.log"
check "finish: package list kept as a log" grep -qx 'foot 1.21.0-2 ii ' "$L/pkgs.txt"
check "finish: log files 0600" test "$(stat -c %a "$L/result" "$L/console.log" "$L/host.log" "$L/code.img" "$L/data.img" "$L/times.txt" | sort -u)" == 600
check "finish: no lvremove on success" test -z "$(grep '^lvremove' "$T/calls")"

# --- finish: the meta is written once ---------------------------------------------------------------
reset
prep cu6a >/dev/null 2>&1
printf 'KATMATE_META_VERSION=1\nAPP_TYPE=other\n' >"$T/var/lib/katmate/app-cu6a.meta"
expect_fail "finish: an existing meta is never replaced" 1 "is frozen, but its meta" finish success exited 0
check "finish: the existing meta is unchanged" grep -qx 'APP_TYPE=other' "$T/var/lib/katmate/app-cu6a.meta"

# --- finish: failure paths remove the snapshot and free the slot ---------------------------------------
fail_case() {
  local name="$1" sr="$2" ec="$3" es="$4" body="$5" pat="$6"
  reset
  prep cu6a >/dev/null 2>&1 || die "prepare failed in the fixture for '$name'"
  printf '%b' "$body" >"$T/console.in"
  : >"$T/calls"
  expect_fail "finish: $name" 1 "$pat" finish "$sr" "$ec" "$es"
  check "finish: $name: snapshot deactivated and removed" test "$(grep -oE '^(lvchange -an vg0/vm_app_cu6a|lvremove vg0/vm_app_cu6a)$' "$T/calls" | tr '\n' '|')" == "lvchange -an vg0/vm_app_cu6a|lvremove vg0/vm_app_cu6a|"
  check "finish: $name: no freeze, no meta, LV gone" test -z "$(grep -- '--permission' "$T/calls")" -a ! -e "$T/var/lib/katmate/app-cu6a.meta" -a -z "$(grep -x vm_app_cu6a "$T/lvs")"
  check "finish: $name: slot 06 released and REMOVE 206 issued" test ! -e "$OWNER" -a -n "$(grep '^ping-client netcfg-remove 3 206' "$T/calls")"
}
ok_console="$(console 'KMB-RESULT OK\r\n')"
fail_case "a FAIL line" success exited 0 "$(console 'KMB-RESULT FAIL apt-install 100\r\n')" "the console reports KMB-RESULT FAIL apt-install 100"
fail_case "a timeout with an OK line" timeout exited 0 "$ok_console" "SERVICE_RESULT=timeout, not success"
fail_case "two OK lines" success exited 0 "$(console 'KMB-RESULT OK\r\nKMB-RESULT OK\r\n')" "holds 2 'KMB-RESULT OK' lines"
fail_case "QEMU exit status 1" exit-code exited 1 "$ok_console" "EXIT_STATUS=1, not exited 0"
fail_case "killed QEMU" signal killed TERM "$ok_console" "EXIT_CODE=killed"
fail_case "no devtmpfs before init" success exited 0 'Run /usr/bin/bash as init process\nKMB-RESULT OK\n' "devtmpfs was not seen mounted before bash ran as init"
fail_case "an empty console" success exited 0 '' "holds 0 'KMB-RESULT OK' lines"

# A stop by katmate-builder-watch: QEMU exits 0 on it, and its reason comes first.
reset
prep cu6a >/dev/null 2>&1
printf 'no progress for 300 s in apt-download\n' >"$STATE/stalled"
console 'KMB-PHASE apt-download 1\r\n' >"$T/console.in"
expect_fail "finish: a build the watch stopped" 1 "result: FAIL stopped by katmate-builder-watch: no progress for 300 s in apt-download; the console holds 0" finish success exited 0

# A data disk whose manifest member no longer hashes to the prepared value.
reset
prep cu6a >/dev/null 2>&1
printf '%b' "$ok_console" >"$T/console.in"
mkdir "$T/other"
printf '2\n' >"$T/other/VERSION"
printf 'kind=debian-manifest\npackages=foot\nrun=foot\n' >"$T/other/manifest"
chmod 0644 "$STATE/data.img"
tar --format=ustar -C "$T/other" -cf "$STATE/data.img" VERSION manifest
rm -rf "$T/other"
expect_fail "finish: a data disk changed after preparation" 1 "the data disk's manifest member hashes to" finish success exited 0

# --- finish: the snapshot is kept, loudly, when it cannot be deactivated ------------------------------
reset
prep cu6a >/dev/null 2>&1
printf '%b' "$(console 'KMB-RESULT FAIL apt-install 100\r\n')" >"$T/console.in"
touch "$T/fail/lvchange-an"
expect_fail "finish: deactivation refused" 1 "could not be deactivated and removed; it is left in place" finish success exited 0
check "finish: deactivation refused: no lvremove" test -z "$(grep '^lvremove' "$T/calls")" -a -n "$(grep -x vm_app_cu6a "$T/lvs")"
check "finish: deactivation refused: WARNING in the result" grep -q '^WARNING the build did not succeed' "$(logdir)/result"

# --- C5's logic: a second build refused at the hold leaves the first alone -----------------------------
reset
INVOCATION_ID=ffffffffffffffffffffffffffffffff "$P" cu6d >/dev/null 2>&1 || die "the first build's preparation failed"
first_owner="$(cat "$OWNER")"
: >"$T/calls"
expect_fail "second build: refused at the hold" 1 "slot 06 of netvm not held for builder_cu6a: slot 06 is held by builder_cu6d with LINK_ID 206" prep cu6a
check "second build: nothing after the hold ran" test -z "$(grep -E '^(lvcreate|ping-client)' "$T/calls")"
check "second build: its record stops before HELD" test "$(cut -d= -f1 "$STATE/state" | tr '\n' ' ')" == "INVOCATION_ID LOG_DIR TARGET NETVM_CID "
: >"$T/calls"
printf 'journal\n' >"$T/console.in"
expect_fail "second build: finish reports the refusal" 1 "refused at preparation: slot 06 of netvm not held for builder_cu6a" finish exit-code exited 1
check "second build: the first build's owner is untouched" test "$(cat "$OWNER")" == "$first_owner"
check "second build: no unhold, no NETCFG REMOVE, no LV operation" test -z "$(grep -E '^(katmate-alloc|ping-client|lvchange|lvremove|lvcreate)' "$T/calls")"
check "second build: the first build's snapshot is there" grep -qx vm_app_cu6d "$T/lvs"
check "second build: the result names the refusal" grep -q '^FAIL refused at preparation: slot 06' "$(logdir)/result"

# --- the hold comes before the appvm check (cu6 H3 ruling 1) -------------------------------------------
# C5 on MINIS: the first build's QEMU has bound the node. The second build
# meets the hold, the one-at-a-time authority, not the node.
reset
INVOCATION_ID=ffffffffffffffffffffffffffffffff "$P" cu6d >/dev/null 2>&1 || die "the first build's preparation failed"
touch "$T/run/katmate/link/netvm/06/appvm"
expect_fail "hold first: a concurrent build with a bound node is refused at the hold" 1 "slot 06 of netvm not held for builder_cu6a: slot 06 is held by builder_cu6d with LINK_ID 206" prep cu6a
check "hold first: the refusal is the hold's, not the node's" test -n "$(grep 'not held for builder_cu6a' "$STATE/refusal")" -a -z "$(grep appvm "$STATE/refusal")"

# A stale node under this run's own hold: refused after the hold, the hold
# released by the finish, the node left (it is not this run's).
stale_node_case() {
  reset
  touch "$T/run/katmate/link/netvm/06/appvm"
  : >"$T/calls"
  expect_fail "stale node$1: refused after the hold" 1 "appvm exists while this run holds slot 06" "$2" cu6a
  : >"$T/calls"
  expect_fail "stale node$1: the finish reports the refusal" 1 "refused at preparation: $T/run/katmate/link/netvm/06/appvm exists while this run holds slot 06" finish exit-code exited 1
}
stale_node_case "" prep
check "stale node: the record holds HELD, no SNAPSHOT" test "$(cut -d= -f1 "$STATE/state" | tr '\n' ' ')" == "INVOCATION_ID LOG_DIR TARGET NETVM_CID HELD "
check "stale node: the hold this run took is released" test ! -e "$OWNER" -a -n "$(grep -x 'katmate-alloc slot unhold netvm 06 builder_cu6a 206' "$T/calls")"
check "stale node: the node is left in place" test -e "$T/run/katmate/link/netvm/06/appvm"
check "stale node: no LV operation" test -z "$(grep -E '^(lvcreate|lvchange|lvremove)' "$T/calls")"
# Null control: a preparation that does not record its hold leaves the slot
# held after the same refusal, so the case above can see a hold not released.
cp "$P" "$P.unrecorded"
# shellcheck disable=SC2016  # literal source text
rw "$P.unrecorded" 'rec HELD "$HOLDER $LINK_ID"' ':'
unrecorded() { INVOCATION_ID="$ID" "$P.unrecorded" "$@"; }
stale_node_case " (null control)" unrecorded
check "stale node (null control): the hold is NOT released" test -e "$OWNER" -a -z "$(grep 'slot unhold' "$T/calls")"

# --- refused after the hold: what was recorded is undone ------------------------------------------------
reset
touch "$T/fail/netcfg-add"
expect_fail "prepare: NETCFG ADD refused" 1 "NETCFG ADD 206 to CID 3 failed" prep cu6a
check "prepare: NETCFG ADD refused: HELD and SNAPSHOT recorded, not NETCFG" test "$(cut -d= -f1 "$STATE/state" | tr '\n' ' ')" == "INVOCATION_ID LOG_DIR TARGET NETVM_CID HELD SNAPSHOT "
: >"$T/calls"
expect_fail "finish after a refused NETCFG ADD" 1 "refused at preparation: NETCFG ADD 206" finish exit-code exited 1
check "finish after a refused NETCFG ADD: slot freed, REMOVE 206, snapshot removed" test ! -e "$OWNER" -a -n "$(grep '^ping-client netcfg-remove 3 206' "$T/calls")" -a -z "$(grep -x vm_app_cu6a "$T/lvs")"

reset
touch "$T/fail/lvcreate"
expect_fail "prepare: lvcreate refused" 1 "lvcreate -s of vg0/vm_tpl_foundation as vm_app_cu6a failed" prep cu6a
: >"$T/calls"
expect_fail "finish after a refused lvcreate" 1 "refused at preparation: lvcreate" finish exit-code exited 1
check "finish after a refused lvcreate: slot freed, no LV operation" test ! -e "$OWNER" -a -z "$(grep -E '^(lvchange|lvremove)' "$T/calls")"

# --- finish acts only under its own invocation ---------------------------------------------------------------
reset
prep cu6a >/dev/null 2>&1
: >"$T/calls"
expect_ok "finish: another invocation's record is not acted on" "nothing of this run is undone" env INVOCATION_ID=ffffffffffffffffffffffffffffffff SERVICE_RESULT=success EXIT_CODE=exited EXIT_STATUS=0 "$F" cu6a
check "finish: another invocation: no call at all" test ! -s "$T/calls" -a -e "$OWNER"
expect_ok "finish: no record at all" "nothing of this run is undone" finish success exited 0 cu6q
expect_fail "finish: usage" 2 "USAGE" "$F"

# --- generations, the switch and a failed rebuild (ADR-045) ---------------------------------------------------
I="$T/var/lib/katmate/instances"
M="$T/var/lib/katmate/app-cu6a.meta"
mkdir -p "$I"
# mkdelta <file> <backing>: a real qcow2 delta in make_delta's form, by the
# host's qemu-img; -u, because the backing is never opened here.
mkdelta() { rm -f "$I/$1"; qemu-img create -q -f qcow2 -F raw -b "$2" -u "$I/$1" 10G; }
# run_build <console text>: one preparation and one finish of the fixture's unit.
run_build() {
  rm -rf "${T:?}/log"
  prep cu6a >/dev/null 2>&1 || return 1
  console "$1" >"$T/console.in"
  finish success exited 0 >/dev/null 2>&1
}
lvset() { sort "$T/lvs" | tr '\n' ' '; }
# rcheck <name> <pattern> <last line>: --check --rebuild cu6a passes, prints the
# pattern, and ends with the TARGET line.
rcheck() {
  local out; n=$((n + 1))
  if out="$(prep --check --rebuild cu6a 2>&1)" && [[ "$out" == *"$2"* && "$(tail -n 1 <<<"$out")" == "$3" ]]; then
    pass "$1"
  else
    fail "$1" "$(tail -n 2 <<<"$out")"
  fi
}

reset
expect_fail "rebuild check: a layer without a meta is not rebuilt" 1 "layer 'cu6a' has no meta ($M), so there is nothing to rebuild. Build it with: katmate-vm build cu6a" prep --check --rebuild cu6a
expect_fail "rebuild check: usage" 2 "USAGE" "$P" --check --rebuild
check "first build: generation A" run_build 'KMB-RESULT OK\r\n'
check "first build: the meta names A" grep -qx 'APP_LV=vg0/vm_app_cu6a' "$M"
expect_fail "a plain check on a built layer names --rebuild" 1 "Rebuild it with: katmate-vm build --rebuild cu6a" prep --check cu6a
rcheck "rebuild check: the meta names A, so B is the target" \
  "may be rebuilt into vg0/vm_app_cu6a.b (T1; the meta names vg0/vm_app_cu6a; vg0/vm_app_cu6a.b absent; no delta backs onto it)" "TARGET=vg0/vm_app_cu6a.b"

# The switch, A to B.
sha_a="$(sha256sum <"$M" | cut -d' ' -f1)"
rm -rf "${T:?}/log"
: >"$T/calls"
expect_ok "rebuild: prepared into B" "prepared: vg0/vm_app_cu6a.b on slot 06 (10.100.1.22), MANIFEST_SHA256 $want_canon; a rebuild, the meta names vg0/vm_app_cu6a" prep cu6a
check "rebuild: the record carries REPLACES, the meta's sha256" grep -qx "REPLACES=$sha_a" "$STATE/state"
check "rebuild: the record lists every step" test "$(cut -d= -f1 "$STATE/state" | tr '\n' ' ')" == "INVOCATION_ID LOG_DIR TARGET REPLACES NETVM_CID HELD SNAPSHOT NETCFG PREP_DONE "
check "rebuild: the snapshot is B" grep -qx 'lvcreate -s --name vm_app_cu6a.b vg0/vm_tpl_foundation' "$T/calls"
check "rebuild: the draft and the projection name B" test -n "$(grep -x 'APP_LV=vg0/vm_app_cu6a.b' "$STATE/meta.draft")" -a -n "$(grep -x 'KM_TARGET_DEV=/dev/vg0/vm_app_cu6a.b' "$STATE/env")"
console 'KMB-RESULT OK\r\n' >"$T/console.in"
: >"$T/calls"
expect_ok "switch: the finish replaces the meta" "meta switched: $M" finish success exited 0
check "switch: the meta is the draft plus APP_BUILT, naming B" test "$(head -n 11 "$M")" == "$(cat "$STATE/meta.draft")" -a "$(sed -n '12s/=.*//p' "$M")" == APP_BUILT -a "$(wc -l <"$M")" == 12
check "switch: the meta is 0644 and its temporary file gone" test "$(stat -c %a "$M")" == 644 -a -z "$(find "$T/var/lib/katmate" -maxdepth 1 -name '.app-*')"
check "switch: B frozen, A left alone" test -n "$(grep -x 'lvchange --permission r vg0/vm_app_cu6a.b' "$T/calls")" -a -z "$(grep -E ' vg0/vm_app_cu6a( |$)' "$T/calls")" -a -n "$(grep -x vm_app_cu6a "$T/lvs")"

# B named: A is the target, and it is still there.
rcheck "rebuild check: the meta names B, so A is the target, reported present" \
  "may be rebuilt into vg0/vm_app_cu6a (T1; the meta names vg0/vm_app_cu6a.b; vg0/vm_app_cu6a present; no delta backs onto it)" "TARGET=vg0/vm_app_cu6a"
rm -rf "${T:?}/log"
expect_fail "rebuild: the unit refuses a target that exists" 1 "vg0/vm_app_cu6a exists already: the generation of layer 'cu6a' that its meta does not name. 'katmate-vm build --rebuild cu6a' removes it when no delta backs onto it." prep cu6a
finish exit-code exited 1 >/dev/null 2>&1 || true
sed -i '/^vm_app_cu6a$/d' "$T/lvs"
check "rebuild B to A" run_build 'KMB-RESULT OK\r\n'
check "rebuild B to A: the meta names A, B is left" test -n "$(grep -x 'APP_LV=vg0/vm_app_cu6a' "$M")" -a -n "$(grep -x 'vm_app_cu6a.b' "$T/lvs")"

# A failed rebuild changes nothing: B is made absent first, as katmate-vm
# build --rebuild does, then the build into it fails.
sed -i '/^vm_app_cu6a.b$/d' "$T/lvs"
cp "$M" "$T/meta.before"
lv_before="$(lvset)"
: >"$T/calls"
run_build 'KMB-RESULT FAIL apt-update 1\r\n' || true
check "failed rebuild: the finish reported the failure" grep -q '^FAIL .*the console reports KMB-RESULT FAIL apt-update 1' "$(logdir)/result"
check "failed rebuild: the meta is byte-identical" cmp -s "$M" "$T/meta.before"
check "failed rebuild: the LV set is identical" test "$(lvset)" == "$lv_before"
check "failed rebuild: only B was touched" test -n "$(grep -x 'lvremove vg0/vm_app_cu6a.b' "$T/calls")" -a -z "$(grep -E ' vg0/vm_app_cu6a( |$)' "$T/calls")"

# The switch refuses a meta that changed during the build; the frozen B stays.
rm -rf "${T:?}/log"
prep cu6a >/dev/null 2>&1 || die "the preparation for the changed-meta case failed"
printf 'CHANGED=1\n' >>"$M"
cp "$M" "$T/meta.changed"
console 'KMB-RESULT OK\r\n' >"$T/console.in"
: >"$T/calls"
expect_fail "switch: a meta changed during the build is not replaced" 1 "is not the meta this rebuild's preparation read (sha256 $(sha256sum <"$T/meta.before" | cut -d' ' -f1), now $(sha256sum <"$T/meta.changed" | cut -d' ' -f1)), so it is not switched" finish success exited 0
check "switch: the changed meta is left as it is" cmp -s "$M" "$T/meta.changed"
check "switch: B is frozen and left, not removed" test -n "$(grep -x 'lvchange --permission r vg0/vm_app_cu6a.b' "$T/calls")" -a -z "$(grep '^lvremove' "$T/calls")"
cp "$T/meta.before" "$M"
sed -i '/^vm_app_cu6a.b$/d' "$T/lvs"

sed -i 's|^APP_LV=.*|APP_LV=vg0/vm_app_gw_w2|' "$M"
expect_fail "rebuild check: a meta naming neither generation is refused" 1 "names APP_LV=vg0/vm_app_gw_w2, which is neither generation of layer 'cu6a' (vg0/vm_app_cu6a, vg0/vm_app_cu6a.b)" prep --check --rebuild cu6a
cp "$T/meta.before" "$M"

# --- the delta scan: no build into a name a delta backs onto (R5) ---------------------------------------------
# The meta names A, so B is the target.
mkdelta app_l71t.qcow2 /dev/vg0/vm_app_cu6a.b
expect_fail "scan: a delta over the target refuses the rebuild and names its instance" 1 "a delta backs onto /dev/vg0/vm_app_cu6a.b, so layer 'cu6a' is not built into it: app_l71t. Renew each with: katmate-vm renew <name>" prep --check --rebuild cu6a
rm -rf "${T:?}/log"
: >"$T/calls"
expect_fail "scan: the unit refuses it too" 1 "a delta backs onto /dev/vg0/vm_app_cu6a.b" prep cu6a
check "scan: refused before the hold, nothing created" test -z "$(grep -E '^(katmate-alloc|lvcreate|ping-client)' "$T/calls")" -a ! -e "$OWNER"
finish exit-code exited 1 >/dev/null 2>&1 || true
# Null control: the same state through a preparation without the scan passes.
cp "$P" "$P.noscan"
# shellcheck disable=SC2016  # literal source text
rw "$P.noscan" 'unbacked "/dev/$VG/$TARGET_LV"' ':'
expect_ok "scan (null control): the same state passes without the scan" "TARGET=vg0/vm_app_cu6a.b" env INVOCATION_ID="$ID" "$P.noscan" --check --rebuild cu6a
# A running instance's delta is read too (-U): a QEMU's write lock, by qemu-io,
# awaited by its open file (a qemu-img probe would race it for the lock).
qemu-io -f raw -c 'sleep 3000' "$I/app_l71t.qcow2" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 100); do
  find "/proc/$holder/fd" -lname "$I/app_l71t.qcow2" 2>/dev/null | grep -q . && break
  sleep 0.02
done
sleep 0.2
# shellcheck disable=SC2016  # the inner shell's own $1
check "scan: the delta is locked (qemu-img info without -U fails)" bash -c '! qemu-img info -f qcow2 "$1" >/dev/null 2>&1' _ "$I/app_l71t.qcow2"
expect_fail "scan: a delta a QEMU holds is still read" 1 "is not built into it: app_l71t." prep --check --rebuild cu6a
wait "$holder" || fail "scan: the qemu-io holder" "it exited $?"
mkdelta app_l71t.qcow2 /dev/vg0/vm_app_cu6a
mkdelta app_web.qcow2 /dev/vg0/vm_app_web
rcheck "scan: deltas over the named generation and over other layers do not refuse" "no delta backs onto it" "TARGET=vg0/vm_app_cu6a.b"
mkdelta app_l71t.qcow2 /dev/vg0/vm_app_cu6a.b
mkdelta app_x.qcow2 /dev/vg0/vm_app_cu6a.b
expect_fail "scan: every instance over the target is named" 1 "is not built into it: app_l71t, app_x." prep --check --rebuild cu6a
rm -f "$I/app_l71t.qcow2" "$I/app_x.qcow2"
mkdelta app_y.qcow2.renew /dev/vg0/vm_app_cu6a.b
expect_fail "scan: a leftover of a renew counts, and is named" 1 "is not built into it: app_y (the leftover $I/app_y.qcow2.renew)." prep --check --rebuild cu6a
rm -f "$I/app_y.qcow2.renew"
: >"$I/app_z.qcow2"
expect_fail "scan: a delta that cannot be read refuses" 1 "qemu-img info of the delta $I/app_z.qcow2 failed" prep --check --rebuild cu6a
rm -f "$I/app_z.qcow2"
# A first build too: a delta left over a removed layer of the same name would
# otherwise open over the new content.
rm -f "$M"
sed -i '/^vm_app_cu6a$/d' "$T/lvs"
mkdelta app_l71t.qcow2 /dev/vg0/vm_app_cu6a
expect_fail "scan: a first build into a name a delta backs onto is refused" 1 "a delta backs onto /dev/vg0/vm_app_cu6a, so layer 'cu6a' is not built into it: app_l71t." prep --check cu6a
rm -f "$I"/*

echo "$((n - fails))/$n passed"
(( fails == 0 ))
