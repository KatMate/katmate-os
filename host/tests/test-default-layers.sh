#!/usr/bin/env bash
# KatMate OS — tests for katmate-default-layers (ADR-043 decision 10, cu7) and
# km-default-layers-notify. Needs no root, no LVM, no VM and no session bus.
#
# Both run from copies whose path constants and uid guard are rewritten to a
# fixture tree, as in test-builder.sh; every rewrite must match, or the
# harness stops. katmate-vm, systemctl, lvs and ping-client are stubs:
# `katmate-vm build` acts out a scenario per layer and leaves the builder's
# record as katmate-builder-prepare and -finish do (state, console.log,
# result); provision makes the delta and the home. busctl, notify-send and
# logger are stubs for the notifier. What this cannot reach: katmate-vm itself
# (cargo test, agent/), the builder (test-builder.sh), systemd's ordering at
# boot, the path unit, and a real notification daemon.
#
# Usage: host/tests/test-default-layers.sh      exit 0 = every case passed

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

# same <name> <want> <have>: the two strings are equal.
same() {
  n=$((n + 1))
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "want '$2', have '$3'"; fi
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
mkdir -p "$T"/{lib,bin,sc,log/builder,etc/katmate/vm,etc/katmate/layer,usr/lib/katmate/layer} \
         "$T"/var/lib/katmate/instances "$T"/run/katmate/link/netvm/06 "$T"/n/xdg
cp "$K/katmate-lib.sh" "$K/katmate-default-layers" "$T/lib/"
rw "$T/lib/katmate-lib.sh" 'KM_ETC_VM="/etc/katmate/vm"' "KM_ETC_VM=\"$T/etc/katmate/vm\""
rw "$T/lib/katmate-lib.sh" 'KM_STATE_DIR="/var/lib/katmate"' "KM_STATE_DIR=\"$T/var/lib/katmate\""
rw "$T/lib/katmate-lib.sh" 'KM_RUN_DIR="/run/katmate"' "KM_RUN_DIR=\"$T/run/katmate\""
rw "$T/lib/katmate-lib.sh" 'KM_LAYER_T3_DIR="/usr/lib/katmate/layer"' "KM_LAYER_T3_DIR=\"$T/usr/lib/katmate/layer\""
rw "$T/lib/katmate-lib.sh" 'KM_LAYER_T1_DIR="/etc/katmate/layer"' "KM_LAYER_T1_DIR=\"$T/etc/katmate/layer\""
H="$T/lib/katmate-default-layers"
rw "$H" 'source /usr/lib/katmate/katmate-lib.sh' "source $T/lib/katmate-lib.sh"
rw "$H" 'export PATH=/usr/bin' "export PATH=$T/bin:/usr/bin"
rw "$H" '(( EUID == 0 ))' '(( 1 ))'
rw "$H" 'LIB=/usr/lib/katmate' "LIB=$T/bin"
rw "$H" 'LOG_ROOT=/var/log/katmate/builder' "LOG_ROOT=$T/log/builder"
rw "$H" 'READY_TIMEOUT=60' 'READY_TIMEOUT=2'
rw "$H" 'READY_POLL=2' 'READY_POLL=0.2'

for f in "$ROOT"/installer/t1/*.toml.in; do
  cp "$f" "$T/etc/katmate/vm/$(basename "$f" .toml.in).toml"
done
python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/run/katmate/link/netvm/06/netvm"

# systemctl: is-active answers sc/netvm-state; show answers the unit's last
# InvocationID, which the katmate-vm stub writes when it "starts" a builder.
cat >"$T/bin/systemctl" <<'EOF'
#!/bin/bash
case "$1" in
  is-active) s="$(cat "$T/sc/netvm-state")"; echo "$s"; [[ "$s" == active ]] ;;
  show) f="$T/sc/id.${*: -1}"; if [[ -f "$f" ]]; then cat "$f"; fi ;;
  *) exit 1 ;;
esac
EOF
# lvs: the VG/LV list, from sc/lvs.
cat >"$T/bin/lvs" <<'EOF'
#!/bin/bash
sed 's/^/  /' "$T/sc/lvs"
EOF
# date: a fixed clock for the build times; everything else is the real date.
cat >"$T/bin/date" <<'EOF'
#!/bin/bash
if [[ "$*" == "+%s" ]]; then echo 1000; else exec /usr/bin/date "$@"; fi
EOF
# sleep: the waits between tries are recorded, not slept.
cat >"$T/bin/sleep" <<'EOF'
#!/bin/bash
if [[ "$1" == *.* ]]; then exec /usr/bin/sleep "$1"; fi
echo "$1" >>"$T/sleeps"
if [[ -f "$T/sc/on-sleep" ]]; then . "$T/sc/on-sleep"; fi
EOF
# ping-client: fails while sc/ping-fails counts down above 0.
cat >"$T/bin/ping-client" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/ping.log"
left="$(cat "$T/sc/ping-fails" 2>/dev/null || echo 0)"
if (( left > 0 )); then echo $((left - 1)) >"$T/sc/ping-fails"; echo "connect: No route to host" >&2; exit 1; fi
echo PONG
EOF
# katmate-vm. sc/build.<layer>: ok (default) | fail <phase> | timeout <phase>
# | stall <phase> | finish | prepare | stale | refuse; of several lines, one
# per build, the last one for every further build. sc/provision.<instance> fails that
# provision; sc/menu fails every menu.
cat >"$T/bin/katmate-vm" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/calls"
case "$1" in
build)
  l="$2"
  read -r kind phase <<<"$(head -n 1 "$T/sc/build.$l" 2>/dev/null || true)"
  if (( $(wc -l 2>/dev/null <"$T/sc/build.$l" || echo 0) > 1 )); then sed -i 1d "$T/sc/build.$l"; fi
  kind="${kind:-ok}"
  if [[ "$kind" == refuse ]]; then echo "[katmate-vm] FATAL: build $l: refused: stub" >&2; exit 1; fi
  seq=$(( $(cat "$T/sc/seq" 2>/dev/null || echo 0) + 1 )); echo "$seq" >"$T/sc/seq"
  id="$(printf '%032x' "$seq")"
  echo "$id" >"$T/sc/id.katmate-builder@$l.service"
  st="$T/run/katmate/builder/$l"; log="$T/log/builder/$l/stamp-$seq"
  mkdir -p "$st" "$log"
  rec_id="$id"; [[ "$kind" != stale ]] || rec_id="$(printf '%032x' 999)"
  printf 'INVOCATION_ID=%s\nLOG_DIR=%s\n' "$rec_id" "$log" >"$st/state"
  case "$kind" in
  ok)
    printf 'KMB-PHASE apt-update 1\nKMB-PHASE apt-install 2\nKMB-PHASE finished 3\nKMB-RESULT OK\n' >"$log/console.log"
    echo OK >"$log/result"
    printf 'KATMATE_META_VERSION=1\n' >"$T/var/lib/katmate/app-$l.meta"
    echo "[katmate-vm] build $l: OK, stub"; exit 0 ;;
  fail)    printf 'KMB-PHASE net 1\nKMB-PHASE %s 2\nKMB-RESULT FAIL %s 100\n' "$phase" "$phase" >"$log/console.log"
           echo "FAIL the console reports KMB-RESULT FAIL $phase 100" >"$log/result" ;;
  timeout) printf 'KMB-PHASE net 1\nKMB-PHASE %s 2\n' "$phase" >"$log/console.log"
           echo "FAIL SERVICE_RESULT=timeout, not success; the console holds 0 'KMB-RESULT OK' lines, not exactly 1" >"$log/result" ;;
  stall)   printf 'KMB-PHASE net-wait 1\nKMB-PHASE %s 2\n' "$phase" >"$log/console.log"
           echo "FAIL stopped by katmate-builder-watch: no progress for 300 s in $phase; the console holds 0 'KMB-RESULT OK' lines, not exactly 1" >"$log/result" ;;
  late)    printf 'KMB-PHASE net-wait 1\nKMB-PHASE %s 2\nKMB-PHASE net-wait 3\n' "$phase" >"$log/console.log"
           echo "FAIL stopped by katmate-builder-watch: no progress for 420 s in net-wait; the console holds 0 'KMB-RESULT OK' lines, not exactly 1" >"$log/result" ;;
  finish)  printf 'KMB-PHASE finished 3\nKMB-RESULT OK\n' >"$log/console.log"
           echo "FAIL the data disk's manifest member hashes to x" >"$log/result" ;;
  prepare|stale) : >"$log/console.log"; echo "FAIL refused at preparation: stub" >"$log/result" ;;
  esac
  echo "[katmate-vm] FATAL: build $l: FAILED: stub" >&2; exit 1 ;;
provision)
  if [[ -f "$T/sc/provision.$2" ]]; then echo "[katmate-vm] FATAL: provision $2: stub" >&2; exit 1; fi
  : >"$T/var/lib/katmate/instances/$2.qcow2"
  echo "vg0/vm_$2_home" >>"$T/sc/lvs"; exit 0 ;;
menu)
  if [[ -f "$T/sc/menu" ]]; then echo "[katmate-vm] FATAL: menu: stub" >&2; exit 1; fi
  exit 0 ;;
esac
exit 2
EOF
chmod +x "$T/bin/"*

# reset: no layer built, no instance provisioned, netVM ready, three T3
# layers, the installer's six T1 files.
reset() {
  rm -rf "$T/run/katmate/default-layers" "$T/run/katmate/builder" "$T/log/builder" "$T/sc" "$T/calls" "$T/ping.log" "$T/sleeps"
  rm -f "$T"/var/lib/katmate/app-*.meta "$T"/var/lib/katmate/instances/* "$T"/usr/lib/katmate/layer/*
  mkdir -p "$T/sc" "$T/log/builder"
  : >"$T/sc/lvs"
  echo active >"$T/sc/netvm-state"
  for l in web office vault; do echo 'kind = "debian-manifest"' >"$T/usr/lib/katmate/layer/$l.toml"; done
}
meta() { for l in "$@"; do printf 'KATMATE_META_VERSION=1\n' >"$T/var/lib/katmate/app-$l.meta"; done; }
calls() { if [[ -f "$T/calls" ]]; then paste -sd '|' "$T/calls"; fi; }
sleeps() { if [[ -f "$T/sleeps" ]]; then paste -sd ' ' "$T/sleeps"; fi; }
st() { sed -n "s/^$1=//p" "$T/run/katmate/default-layers/status"; }
run() { "$H"; }

# --- 1. nothing to do -------------------------------------------------------------
reset
meta web office vault
expect_ok "no-op: every T3 layer has a meta, exit 0" "nothing to do" run
same "no-op: STATE nothing" nothing "$(st STATE)"
same "no-op: no katmate-vm call, no PING" "" "$(calls)$(cat "$T/ping.log" 2>/dev/null)"
same "no-op: status 0644 in a 0755 directory, no temporary left" "644 755 status" \
  "$(stat -c %a "$T/run/katmate/default-layers/status") $(stat -c %a "$T/run/katmate/default-layers") $(ls -A "$T/run/katmate/default-layers")"
printf 'class = "app"\nclass = "app"\n' >"$T/etc/katmate/vm/app_bad.toml"
expect_ok "no-op: reads no T1 file (a broken one changes nothing)" "nothing to do" run
rm "$T/etc/katmate/vm/app_bad.toml"
rm "$T"/usr/lib/katmate/layer/*
rm "$T"/var/lib/katmate/app-*.meta
expect_ok "no-op: no T3 manifest at all" "nothing to do" run
expect_fail "usage: no arguments taken" 2 "USAGE" "$H" extra

# --- 2. order, provisioning, menu after each layer ------------------------------------
reset
echo 'kind = "debian-manifest"' >"$T/usr/lib/katmate/layer/zeta.toml"
expect_ok "order: five instances, four layers, exit 0" "" run
same "order: most instances first, ties by name, a provision per instance, menu after each layer" \
  "build web|provision app_personal|provision app_sandbox|provision app_web|menu|build office|provision app_work|menu|build vault|provision app_vault|menu|build zeta|menu" \
  "$(calls)"
same "order: STATE done, five ready" "done|app_personal app_sandbox app_web app_work app_vault" "$(st STATE)|$(st READY)"
same "order: one event per layer after the start (SEQ 5)" 5 "$(st SEQ)"
same "order: the last event" "zeta built in 0 s; no AppVM on it" "$(st EVENT)"
same "order: the summary" "default layers: web built in 0 s, office built in 0 s, vault built in 0 s, zeta built in 0 s; 5 AppVMs ready" "$(st SUMMARY)"
same "order: PING at netVM's CID from its T1" "ping 3" "$(cat "$T/ping.log")"
summary_order="$(st SUMMARY)"

# --- 3. only layers built in this run --------------------------------------------------
reset
meta web
printf 'class = "app"\ncid = 40\nmanifest = "web"\n' >"$T/etc/katmate/vm/app_new.toml"
expect_ok "this run only: web built earlier" "" run
same "this run only: no web instance touched, a later T1 on web included" \
  "build office|provision app_work|menu|build vault|provision app_vault|menu" "$(calls)"
rm "$T/etc/katmate/vm/app_new.toml"

# --- 4. home and delta, one of two -----------------------------------------------------
reset
echo "vg0/vm_app_personal_home" >>"$T/sc/lvs"
: >"$T/var/lib/katmate/instances/app_sandbox.qcow2"
echo "vg0/vm_app_web_home" >>"$T/sc/lvs"
: >"$T/var/lib/katmate/instances/app_web.qcow2"
out="$(run 2>&1)" && rc=0 || rc=$?
same "one of two: exit 0, not a failure" 0 "$rc"
same "one of two: neither provisioned, both present left too" \
  "build web|menu|build office|provision app_work|menu|build vault|provision app_vault|menu" "$(calls)"
same "one of two: in the status" "app_personal app_sandbox" "$(st PARTIAL)"
n=$((n + 1))
if grep -qxF '[katmate-default-layers] WARNING: app_personal (home without delta): left as it is; repair it: katmate-vm renew app_personal' <<<"$out" \
   && grep -qxF '[katmate-default-layers] WARNING: app_sandbox (delta without home): left as it is; it is not repaired: katmate-vm renew needs the home, and makes none' <<<"$out" \
   && grep -qF 'app_web: home LV and delta present; left as it is' <<<"$out"; then
  pass "one of two: a journal line for each"
else
  fail "one of two: a journal line for each" "$out"
fi
same "one of two: the delta is left as it was, no home made" "0|0" \
  "$(stat -c %s "$T/var/lib/katmate/instances/app_sandbox.qcow2")|$(grep -c app_sandbox "$T/sc/lvs" || true)"

# --- 5. network failures wait, other failures go on --------------------------------------
P_WEB="provision app_personal|provision app_sandbox|provision app_web|menu"
P_ALL="build web|$P_WEB|build office|provision app_work|menu|build vault|provision app_vault|menu"
reset
printf 'fail net-wait\nfail net-wait\nfail net-wait\nfail net-wait\nfail net-wait\nfail net-wait\nok\n' >"$T/sc/build.web"
out="$(run 2>&1)" && rc=0 || rc=$?
same "net-wait: built once the network is there, exit 0" "0|done" "$rc|$(st STATE)"
same "net-wait: the same layer again, more often than NET_TRIES, then the others" \
  "build web|build web|build web|build web|build web|build web|$P_ALL" "$(calls)"
same "net-wait: the waits double up to 5 min" "30 60 120 240 300 300" "$(sleeps)"
same "net-wait: one event for the waiting, then one per layer (SEQ 5)" 5 "$(st SEQ)"
same "net-wait: the event says what to check" 1 \
  "$(grep -cxF "[katmate-default-layers] no connection to Debian's servers yet: web is built as soon as there is one, without a reboot. Is the network cable in?" <<<"$out" || true)"

# The status while it waits, copied by the sleep stub.
reset
printf 'fail net-wait\nok\n' >"$T/sc/build.web"
echo 'cp "$T/run/katmate/default-layers/status" "$T/waiting"' >"$T/sc/on-sleep"
run >/dev/null 2>&1 || true
same "net-wait: the status while waiting" \
  "STATE=waiting|SUMMARY=default layers: web waiting for the network, office waiting, vault waiting; 0 AppVMs ready|LAYER_web=waiting for the network" \
  "$(grep -E '^(STATE|SUMMARY|LAYER_web)=' "$T/waiting" | paste -sd '|')"

# netVM restarted during a wait (a new uplink): no try before it answers.
reset
printf 'fail net-wait\nok\n' >"$T/sc/build.web"
echo 'if [[ ! -f "$T/sc/once" ]]; then : >"$T/sc/once"; echo inactive >"$T/sc/netvm-state"; else echo active >"$T/sc/netvm-state"; fi' >"$T/sc/on-sleep"
expect_ok "net-wait: netVM restarted meanwhile" "netVM not ready: katmate-sys-driver@netvm.service is inactive" run
same "net-wait: netVM waited for, then every layer built" "30 30|build web|$P_ALL" "$(sleeps)|$(calls)"

reset
printf 'fail apt-download\nstall apt-download\nok\n' >"$T/sc/build.web"
out="$(run 2>&1)" && rc=0 || rc=$?
same "download: the third try builds it, exit 0" "0|30 60|build web|build web|$P_ALL" "$rc|$(sleeps)|$(calls)"
same "download: a stop by the host's watch is named" 1 "$(grep -c 'failed in apt-download (stalled)$' <<<"$out" || true)"

reset
echo "fail apt-download" >"$T/sc/build.web"
expect_fail "download: three tries, then the next layer; exit 1" 1 "web: the download broke off; it is tried again, without a reboot" run
same "download: the others are built" \
  "build web|build web|build web|build office|provision app_work|menu|build vault|provision app_vault|menu" "$(calls)"
same "download: FAILED and the summary" \
  "web:apt-download|default layers: web failed in apt-download, office built in 0 s, vault built in 0 s; 2 AppVMs ready; web tried again at the next boot, or now with: sudo systemctl start katmate-default-layers" \
  "$(st FAILED)|$(st SUMMARY)"
same "download: the last event says it stopped, and how to go on without a reboot" \
  "critical|stopped, without web: tried again at the next boot, or now with: sudo systemctl start katmate-default-layers" "$(st URGENCY)|$(st EVENT)"

# Ended from outside while it waited for the network, after a part of the
# download: three tries, not without a limit.
reset
echo "late apt-download" >"$T/sc/build.web"
out="$(timeout 20 "$H" 2>&1)" && rc=0 || rc=$?   # without a limit it never ends
same "download: a net-wait after it counts as the download's" \
  "1|web:apt-download|30 60|build web|build web|build web|build office|provision app_work|menu|build vault|provision app_vault|menu" \
  "$rc|$(st FAILED)|$(sleeps)|$(calls)"

# A layer given up leaves nothing behind for the next one's waiting.
reset
printf 'fail net-wait\nfail apt-download\n' >"$T/sc/build.web"
printf 'fail net-wait\nok\n' >"$T/sc/build.office"
out="$(run 2>&1)" && rc=0 || rc=$?
same "given up: the next layer waits from the start again" "1|web:apt-download|30 60 120 30" "$rc|$(st FAILED)|$(sleeps)"
same "given up: and its waiting is an event" 1 \
  "$(grep -cxF "[katmate-default-layers] no connection to Debian's servers yet: office is built as soon as there is one, without a reboot. Is the network cable in?" <<<"$out" || true)"

reset
printf 'timeout apt-update\nok\n' >"$T/sc/build.web"
expect_ok "download: a timeout in apt-update is tried again too" "failed in apt-update (timeout)" run

# A meta that appears during a wait: ADR-032's write set covers only layers
# built in this run.
reset
printf 'fail net-wait\n' >"$T/sc/build.web"
echo 'printf "KATMATE_META_VERSION=1\n" >"$T/var/lib/katmate/app-web.meta"' >"$T/sc/on-sleep"
expect_ok "elsewhere: a layer built by hand during a wait, exit 0" "web: built outside this run, so its AppVMs are not provisioned here" run
same "elsewhere: not built again, its instances not touched" "build web|build office|provision app_work|menu|build vault|provision app_vault|menu" "$(calls)"
same "elsewhere: in the status" "done|built outside this run" "$(st STATE)|$(st LAYER_web)"

reset
echo "fail apt-install" >"$T/sc/build.office"
out="$(run 2>&1)" && rc=0 || rc=$?
same "other phase: office fails in apt-install, exit 1, no wait" "1|" "$rc|$(sleeps)"
same "other phase: vault still built" "build web|$P_WEB|build office|build vault|provision app_vault|menu" "$(calls)"
same "other phase: office's event in the journal" 1 "$(grep -cxF '[katmate-default-layers] office: build failed in apt-install' <<<"$out" || true)"
same "other phase: STATE failed, FAILED office only" "failed|office:apt-install" "$(st STATE)|$(st FAILED)"

# --- 6. how the phase is read ---------------------------------------------------------------
for c in "finish:finish" "prepare:prepare" "stale:prepare" "refuse:check" "timeout mount:mount (timeout)" "fail x;y:unknown"; do
  reset
  echo "${c%%:*}" >"$T/sc/build.web"
  run >/dev/null 2>&1 || true
  same "phase: '${c%%:*}' read as ${c#*:}, the run goes on" "failed in ${c#*:}|built 0 s" "$(st LAYER_web)|$(st LAYER_office)"
done
# A refusal before the unit started never reads an earlier run's record.
reset
echo "fail apt-install" >"$T/sc/build.web"
run >/dev/null 2>&1 || true
echo refuse >"$T/sc/build.web"
run >/dev/null 2>&1 || true
same "phase: a refusal after a failed run is check, not the old phase" "failed in check" "$(st LAYER_web)"

# --- 7. provision and menu failures ----------------------------------------------------------
reset
: >"$T/sc/provision.app_personal"
expect_fail "provision failure: exit 1" 1 "" run
same "provision failure: the others go on" \
  "build web|provision app_personal|provision app_sandbox|provision app_web|menu|build office|provision app_work|menu|build vault|provision app_vault|menu" "$(calls)"
same "provision failure: FAILED, READY" "app_personal:provision|app_sandbox app_web app_work app_vault" "$(st FAILED)|$(st READY)"
reset
: >"$T/sc/menu"
expect_fail "menu failure: exit 1" 1 "" run
same "menu failure: in FAILED and the event" "menu menu menu|vault built in 0 s; app_vault ready; the menu was not updated" "$(st FAILED)|$(st EVENT)"

# --- 8. netVM readiness ---------------------------------------------------------------------
reset
echo inactive >"$T/sc/netvm-state"
expect_fail "ready: netVM inactive, exit 1" 1 "netVM not ready after 2 s (katmate-sys-driver@netvm.service is inactive)" run
same "ready: no build, every layer not tried" "|not-tried not-tried not-tried" "$(calls)|$(st LAYER_web) $(st LAYER_office) $(st LAYER_vault)"
same "ready: STATE failed, netvm" "failed|netvm" "$(st STATE)|$(st FAILED)"
reset
echo 1000 >"$T/sc/ping-fails"
expect_fail "ready: no PING answer, exit 1" 1 "no PING answer at CID 3: connect: No route to host" run
reset
mv "$T/run/katmate/link/netvm/06/netvm" "$T/netvm.away"
expect_fail "ready: slot 06 node absent, exit 1" 1 "netvm/06/netvm is not a socket" run
mv "$T/netvm.away" "$T/run/katmate/link/netvm/06/netvm"
reset
echo 2 >"$T/sc/ping-fails"
expect_ok "ready: PING answered on the third poll, the run goes on" "netVM ready" run
same "ready: three PINGs" 3 "$(wc -l <"$T/ping.log")"

# --- 9. a refused run --------------------------------------------------------------------------
reset
printf 'class = "app"\nclass = "app"\n' >"$T/etc/katmate/vm/app_bad.toml"
expect_fail "refused: an unreadable T1 file, exit 1, no build" 1 "duplicate key 'class'" run
same "refused: in the status" "failed|refused|" "$(st STATE)|$(st FAILED)|$(calls)"
n=$((n + 1))
if [[ "$(st EVENT)" == "default layers refused: "*"duplicate key 'class'"*"; tried again at the next boot, or now with: sudo systemctl start katmate-default-layers" ]]; then pass "refused: the event names the reason"; else fail "refused: the event names the reason" "$(st EVENT)"; fi
rm "$T/etc/katmate/vm/app_bad.toml"

# --- 10. km-default-layers-notify ------------------------------------------------------------------
N="$T/lib/km-default-layers-notify"
cp "$ROOT/desktop/bin/km-default-layers-notify" "$N"
rw "$N" 'STATUS=/run/katmate/default-layers/status' "STATUS=$T/n/status"
rw "$N" 'WAIT_SECS=30' 'WAIT_SECS=2'
mkdir -p "$T/nbin"
cat >"$T/nbin/busctl" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/n/busctl.log"
left="$(cat "$T/n/unowned" 2>/dev/null || echo 0)"
if (( left > 0 )); then echo $((left - 1)) >"$T/n/unowned"; echo "b false"; else echo "b true"; fi
EOF
cat >"$T/nbin/notify-send" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >"$T/n/shown"
[[ ! -f "$T/n/notify-fails" ]]
EOF
cat >"$T/nbin/logger" <<'EOF'
#!/bin/bash
echo "$*" >>"$T/n/logger.log"
EOF
chmod +x "$T/nbin/"*
nreset() { rm -f "$T/n/status" "$T/n/shown" "$T/n/logger.log" "$T/n/busctl.log" "$T/n/unowned" "$T/n/notify-fails" "$T/n/xdg"/*; }
# status <run> <seq> <state> <urgency> <event> <summary>
nstatus() { printf 'RUN=%s\nSEQ=%s\nSTATE=%s\nURGENCY=%s\nEVENT=%s\nSUMMARY=%s\n' "$@" >"$T/n/status"; }
notify() { PATH="$T/nbin:$PATH" XDG_RUNTIME_DIR="$T/n/xdg" "$N"; }
shown() { if [[ -f "$T/n/shown" ]]; then paste -sd '|' "$T/n/shown"; fi; }

nreset
expect_ok "notify: no status file, nothing shown" "" notify
same "notify: no status file, no notify-send" "" "$(shown)"
nstatus r1 1 nothing normal "nothing to do" "nothing to do"
expect_ok "notify: nothing to do shows nothing" "" notify
same "notify: nothing to do, no notify-send and no bus call" "" "$(shown)$(cat "$T/n/busctl.log" 2>/dev/null)"
nstatus r1 2 building normal "web built in 84 s; app_web ready" "default layers: web built in 84 s, office building <&> x; 1 AppVMs ready"
expect_ok "notify: first sight shows the summary" "" notify
same "notify: the summary, escaped, normal" "--app-name=KatMate|-u|normal|KatMate: default layers|default layers: web built in 84 s, office building &lt;&amp;&gt; x; 1 AppVMs ready" "$(shown)"
same "notify: the bus driver asked, nothing activated" "--user --auto-start=no call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus NameHasOwner s org.freedesktop.Notifications" "$(cat "$T/n/busctl.log")"
rm -f "$T/n/shown"
expect_ok "notify: same run, same SEQ (a state change only)" "" notify
same "notify: nothing shown again" "" "$(shown)"
nstatus r1 3 building critical "office: build failed in apt-install; tried again at the next boot" "s"
expect_ok "notify: a new event" "" notify
same "notify: the event, critical" "--app-name=KatMate|-u|critical|KatMate: default layers|office: build failed in apt-install; tried again at the next boot" "$(shown)"
nstatus r2 1 waiting normal "building web" "default layers: web waiting; 0 AppVMs ready"
expect_ok "notify: a new run" "" notify
same "notify: a new run shows its summary" "default layers: web waiting; 0 AppVMs ready" "$(shown | cut -d'|' -f5)"
nreset
nstatus r1 1 building normal e s
echo 1000 >"$T/n/unowned"
expect_fail "notify: no owner for the bus name, exit 1 after the wait" 1 "" notify
n=$((n + 1))
if [[ ! -f "$T/n/shown" && "$(cat "$T/n/logger.log")" == "-t km-default-layers-notify -- org.freedesktop.Notifications has no owner after 2 s (bus: b false); not shown: s" ]]; then
  pass "notify: no owner, nothing sent, one journal line"
else
  fail "notify: no owner, nothing sent, one journal line" "$(cat "$T/n/logger.log" 2>&1)"
fi
nreset
nstatus r1 1 building normal e s
echo 1 >"$T/n/unowned"
expect_ok "notify: the owner appears during the wait" "" notify
same "notify: shown after the second ask" "2|s" "$(wc -l <"$T/n/busctl.log")|$(shown | cut -d'|' -f5)"
nreset
nstatus r1 1 building normal e s
: >"$T/n/notify-fails"
expect_fail "notify: notify-send fails, exit 1" 1 "" notify
same "notify: not recorded as seen, so tried again" "" "$(cat "$T/n/xdg/katmate-default-layers-notify.seen" 2>/dev/null)"
# The helper's own status, read by the notifier: case 2's run.
nreset
reset
echo 'kind = "debian-manifest"' >"$T/usr/lib/katmate/layer/zeta.toml"
run >/dev/null
cp "$T/run/katmate/default-layers/status" "$T/n/status"
expect_ok "notify: the helper's status file" "" notify
same "notify: the helper's summary shown" "$summary_order" "$(shown | cut -d'|' -f5)"

echo "$((n - fails))/$n passed"
(( fails == 0 ))
