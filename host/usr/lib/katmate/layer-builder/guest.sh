# shellcheck shell=bash
# guest.sh — the layer builder's program (ADR-043 §3, §4)
#
# T4 program, installed at /usr/lib/katmate/layer-builder/guest.sh, mode 0644.
# Never executed on the host: katmate-builder-prepare copies it, newline-padded
# to whole sectors, onto the builder's read-only code disk, and the guest
# kernel runs it as PID 1 (`init=/usr/bin/bash /dev/vdc`; no `--`, INVARIANTS).
#
# Disks: vda the foundation (root, ro), vdb the target thin snapshot (rw), vdc
# this program, vdd a ustar data disk with VERSION (2) and manifest, the
# canonical bytes of the layer's manifest (km_manifest_canonical in
# katmate-lib.sh). No vsock: every result leaves as a KMB-* line on the serial
# console, which the host treats as untrusted guest output and logs only. The
# network is configured here from km.* because katmate-init does not run in
# this VM; this is the second implementation ADR-043 §4 accepts, and it changes
# with ADR-038's. The script ends by rebooting, which under `-no-reboot` ends
# QEMU; panic=-1 covers an unplanned exit.
#
# Self-contained (cu6 H1): build/lib.sh is not shipped, so die, chroot_run and
# the ADR-038 §7 resolver-link pair are written here as well as there.

set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C
umask 022

PHASE=start
RESULT=""
T=/run/kmb/target
PKG_RE='^[a-z0-9][a-z0-9+.-]*$'
QUAD_RE='^([0-9]{1,3}\.){3}[0-9]{1,3}$'

die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }
phase() { PHASE="$1"; printf 'KMB-PHASE %s %s\n' "$1" "$(date +%s.%N)"; }
chroot_run() { local mnt="$1"; shift; chroot "$mnt" /usr/bin/env DEBIAN_FRONTEND=noninteractive "$@"; }

# ADR-038 §7: /etc/resolv.conf is the relative link ../run/resolv.conf, and no
# build-time copy stays in the image beneath init's /run tmpfs.
resolv_link_install() {
  local mnt="$1"
  rm -f "$mnt/run/resolv.conf"
  ln -sfn ../run/resolv.conf "$mnt/etc/resolv.conf"
}
resolv_link_check() {
  local mnt="$1" got
  got="$(readlink "$mnt/etc/resolv.conf" || true)"
  [[ "$got" == "../run/resolv.conf" ]] \
    || die "$mnt/etc/resolv.conf is not the relative link ../run/resolv.conf (ADR-038 §7): $(ls -ld "$mnt/etc/resolv.conf" 2>&1)"
  [[ ! -e "$mnt/run/resolv.conf" && ! -L "$mnt/run/resolv.conf" ]] \
    || die "$mnt/run/resolv.conf exists in the image (ADR-038 §7): $(ls -ld "$mnt/run/resolv.conf" 2>&1)"
}

finish() {
  local rc=$?
  set +e
  [[ "$RESULT" == OK ]] || printf 'KMB-RESULT FAIL %s %s\n' "$PHASE" "$rc"
  umount -R "$T" 2>/dev/null
  sync
  echo b >/proc/sysrq-trigger
}
trap finish EXIT

phase pid1
printf 'KMB-PID1 pid=%s argv0=%s\n' "$$" "$0"

mount -t proc proc /proc
mount -t sysfs sys /sys
printf 'KMB-ARGV %s\n' "$(tr '\0' ' ' </proc/1/cmdline)"
printf 'KMB-DEVTMPFS %s\n' "$(grep -E '^[^ ]+ /dev devtmpfs ' /proc/mounts || echo ABSENT)"
mount -t tmpfs -o mode=0755,nosuid,nodev run /run
mount -t tmpfs -o mode=1777,nosuid,nodev tmp /tmp
mkdir -p /dev/pts
mount -t devpts -o gid=5,mode=620 devpts /dev/pts
ln -sfn /proc/self/fd /dev/fd
ln -sfn /proc/self/fd/0 /dev/stdin
ln -sfn /proc/self/fd/1 /dev/stdout
ln -sfn /proc/self/fd/2 /dev/stderr
printf 'KMB-CLOCK %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# --- disks: the target must be the only writable one, and not the root -------
phase disks
for d in vda vdb vdc vdd; do
  printf 'KMB-DISK %s dev=%s sectors=%s ro=%s\n' "$d" \
    "$(</sys/block/$d/dev)" "$(</sys/block/$d/size)" "$(</sys/block/$d/ro)"
done
[[ "$(</sys/block/vdb/ro)" == 0 ]] || die "vdb is read-only; it must be the target"
for d in vda vdc vdd; do
  [[ "$(</sys/block/$d/ro)" == 1 ]] || die "$d is writable; only vdb may be"
done
root_dev="$(stat -c '%Hd:%Ld' /)"
[[ "$root_dev" == "$(</sys/block/vda/dev)" ]] \
  || die "/ is on $root_dev, not on vda ($(</sys/block/vda/dev))"

# --- network, from km.* (ADR-038's shape, applied with ip) ---------------------
phase net
read -ra TOKS </proc/cmdline
kmval() {
  local t
  for t in "${TOKS[@]}"; do
    [[ "$t" == "km.$1="* ]] && { printf '%s' "${t#*=}"; return 0; }
  done
  return 1
}
IP="$(kmval ip)"; GW="$(kmval gw)"; DNS="$(kmval dns)"
NAME="$(kmval name || true)"
for v in "$IP" "$GW" "$DNS"; do
  [[ "$v" =~ $QUAD_RE ]] || die "km.* value '$v' is not a dotted quad"
done
[[ -z "$NAME" ]] || printf '%s' "$NAME" >/proc/sys/kernel/hostname

nics=()
for d in /sys/class/net/*; do
  [[ -e "$d/device" ]] && nics+=("${d##*/}")
done
(( ${#nics[@]} == 1 )) || die "expected one device-backed link, found ${#nics[@]}: ${nics[*]}"
NIC="${nics[0]}"
ip link set lo up
ip link set "$NIC" up
ip addr add "$IP/32" dev "$NIC"
ip route add default via "$GW" dev "$NIC" onlink
printf 'nameserver %s\n' "$DNS" >/run/resolv.conf
printf 'KMB-NET-UP %s %s/32 via %s dns %s\n' "$NIC" "$IP" "$GW" "$DNS"

netc() {
  printf 'KMB-NET %s rx=%s tx=%s\n' "$1" \
    "$(rx)" "$(</sys/class/net/$NIC/statistics/tx_bytes)"
}
rx() { printf '%s' "$(</sys/class/net/$NIC/statistics/rx_bytes)"; }

# --- downloads, bounded (ADR-043, note of 2026-12-30) --------------------------
# apt runs without its own retries, and into a pipe. With them, one failed item
# and a full queue make it spin (Debian #1111554), and on a terminal every turn
# redraws the progress: a flood on the serial console that starves the CPU
# serving it, timers and network included (the vault build of gate B1, 20 min).
# The attempts and their bounds are here. They need this guest's timers; the
# bound that does not is katmate-builder-watch's, on the host, from KMB-PHASE
# and KMB-RX.
NET_WAIT_SECS=300
TRIES=5
TRIES_MAX=60
STALL_SECS=60
STALL_BYTES=262144
FETCHED=""   # set once an attempt at a download has run
APT_NET=(-q -o Acquire::Retries=0 -o Acquire::http::Timeout=20)

# inrelease_ok <file> <suite>: Debian's InRelease by its form, because a
# captive portal answers every address with its own page. The signature is
# apt-get update's to verify.
inrelease_ok() {
  [[ "$(head -n 1 "$1")" == '-----BEGIN PGP SIGNED MESSAGE-----' ]] \
    && grep -qxF 'Origin: Debian' "$1" \
    && grep -qxF "Codename: $2" "$1" \
    && [[ "$(tail -n 1 "$1")" == '-----END PGP SIGNATURE-----' ]]
}

# mirror_missing: nothing when every source of the image gives its InRelease,
# else the first that does not, and why.
mirror_missing() {
  local src uri suite f=/tmp/inrelease
  for src in "${SOURCES[@]}"; do
    read -r uri suite <<<"$src"
    rm -f "$f"
    if ! timeout -k 5 30 /usr/lib/apt/apt-helper "${APT_NET[@]}" \
        download-file "$uri/dists/$suite/InRelease" "$f" >/tmp/helper.out 2>&1; then
      printf '%s: %s' "$uri" "$(grep -a -m1 '^E: ' /tmp/helper.out || echo 'no answer in 30 s')"
      return
    fi
    if ! inrelease_ok "$f" "$suite"; then
      printf '%s: the answer is not the InRelease of %s (a captive portal?)' "$uri" "$suite"
      return
    fi
  done
}

# net_wait <phase>: until every mirror answers. Giving up is a failure of
# net-wait, which katmate-default-layers repeats without a limit; once an
# attempt at a download has run it is a failure of <phase>, because a new build
# starts from nothing and would fetch it all again.
net_wait() {
  local t0=$SECONDS why last=""
  phase net-wait
  while why="$(mirror_missing)"; [[ -n "$why" ]]; do
    [[ "$why" == "$last" ]] || printf 'KMB-NET-WAIT %s\n' "$why"
    last="$why"
    if (( SECONDS - t0 >= NET_WAIT_SECS )); then
      [[ -z "$FETCHED" ]] || phase "$1"
      die "no mirror within $NET_WAIT_SECS s: $why"
    fi
    sleep 2
  done
  printf 'KMB-NET-WAIT ok after %s s\n' "$((SECONDS - t0))"
}

# bounded <cmd...>: runs it in the target, in its own process group, and ends
# it when fewer than STALL_BYTES arrive in STALL_SECS.
bounded() {
  local pid reader rc=0 t=0 mark now
  mark="$(rx)"
  rm -f /run/kmb/out
  mkfifo /run/kmb/out
  grep -a --line-buffered '' </run/kmb/out &
  reader=$!
  setsid chroot "$T" /usr/bin/env DEBIAN_FRONTEND=noninteractive "$@" </dev/null >/run/kmb/out 2>&1 &
  pid=$!
  while sleep 1; kill -0 "$pid" 2>/dev/null; do
    t=$((t + 1))
    (( t % 30 )) || printf 'KMB-RX %s\n' "$(rx)"
    (( t % STALL_SECS == 0 )) || continue
    now="$(rx)"
    if (( now - mark < STALL_BYTES )); then
      printf 'KMB-STALL %s bytes in %s s: attempt ended\n' "$((now - mark))" "$STALL_SECS"
      kill -TERM -- "-$pid" 2>/dev/null || true
      sleep 5
      kill -KILL -- "-$pid" 2>/dev/null || true
      break
    fi
    mark="$now"
  done
  wait "$pid" || rc=$?
  wait "$reader" || true
  return "$rc"
}

# kept: bytes of what apt has fetched and keeps, finished files and partial
# ones. apt asks for the rest of a partial file only.
kept() {
  find "$T/var/lib/apt/lists" "$T/var/cache/apt/archives" -type f ! -name lock ! -name '*.FAILED' \
    -printf '%s\n' | awk '{ s += $1 } END { printf "%.0f", s }'
}

# fetch <phase> <cmd...>: attempts, each once the mirrors answer, until one
# succeeds. On a line that stalls in every larger download an attempt is still
# worth making while it brings something: only TRIES in a row that kept nothing
# new end the phase, and TRIES_MAX in all.
fetch() {
  local name="$1" n idle=0 rc=0 best now
  shift
  best="$(kept)"
  for (( n = 1; n <= TRIES_MAX; n++ )); do
    net_wait "$name"
    phase "$name"
    FETCHED=1
    rc=0
    bounded "$@" || rc=$?
    now="$(kept)"
    if (( now > best )); then idle=0; else idle=$((idle + 1)); fi
    printf 'KMB-TRY %s %s rc=%s kept=%s new=%s idle=%s/%s\n' \
      "$name" "$n" "$rc" "$now" "$((now > best ? now - best : 0))" "$idle" "$TRIES"
    (( rc != 0 )) || return 0
    (( now <= best )) || best="$now"
    (( idle < TRIES )) || break
  done
  printf 'ERROR: %s given up after %s attempts, the last %s without anything new\n' "$name" "$((n > TRIES_MAX ? TRIES_MAX : n))" "$idle"
  exit "$rc"
}

# --- manifest, from the data disk; revalidated here --------------------------
# The member is km_manifest_canonical's three lines; anything else is refused,
# and the lists are re-emitted and compared byte for byte.
phase manifest
members="$(tar -tf /dev/vdd | tr '\n' ' ')"
[[ "$members" == "VERSION manifest " ]] || die "data disk lists '$members', expected 'VERSION manifest'"
[[ "$(tar -xOf /dev/vdd VERSION)" == 2 ]] || die "data disk VERSION is not 2"
mapfile -t LINES < <(tar -xOf /dev/vdd manifest)
(( ${#LINES[@]} == 3 )) || die "manifest member has ${#LINES[@]} lines, expected 3"
[[ "${LINES[0]}" == "kind=debian-manifest" ]] || die "manifest member line 1 is '${LINES[0]}', not kind=debian-manifest"
[[ "${LINES[1]}" == packages=* ]] || die "manifest member line 2 is not packages="
[[ "${LINES[2]}" == run=* ]] || die "manifest member line 3 is not run="
read -ra PKGS <<<"${LINES[1]#packages=}"
read -ra RUNS <<<"${LINES[2]#run=}"
(( ${#PKGS[@]} > 0 )) || die "packages is empty"
(( ${#RUNS[@]} > 0 )) || die "run is empty"
for p in "${PKGS[@]}" "${RUNS[@]}"; do
  [[ "$p" =~ $PKG_RE ]] || die "manifest entry '$p' is not a package name"
done
cmp -s <(tar -xOf /dev/vdd manifest) \
       <(printf 'kind=debian-manifest\npackages=%s\nrun=%s\n' "${PKGS[*]}" "${RUNS[*]}") \
  || die "manifest member is not in the canonical form"
printf 'KMB-MANIFEST packages=%s run=%s sha256=%s\n' "${#PKGS[@]}" "${#RUNS[@]}" \
  "$(tar -xOf /dev/vdd manifest | sha256sum | cut -d' ' -f1)"

# --- build: the layer's packages, against vdb ---------------------------------
phase mount
mkdir -p "$T"
mount -t ext4 /dev/vdb "$T"
mount -t proc proc "$T/proc"
mount -t sysfs sys "$T/sys"
mount --rbind /dev "$T/dev"
mount --make-rslave "$T/dev"
resolv_link_check "$T"
cp /run/resolv.conf "$T/run/resolv.conf"

mapfile -t SOURCES < <(sed -n -E 's/^deb (http:[^ ]+) ([^ ]+) .*/\1 \2/p' "$T/etc/apt/sources.list")
(( ${#SOURCES[@]} > 0 )) || die "the image's sources.list has no 'deb http:' line"

netc before-update
# Error-Mode=any: without it apt-get update exits 0 when a source could not be
# reached, the security one included. CompressionTypes=xz: when Packages.xz
# breaks off, apt would start the larger Packages.gz beside it. Languages=none:
# no build reads the translated descriptions.
fetch apt-update apt-get update "${APT_NET[@]}" -o APT::Update::Error-Mode=any \
  -o Acquire::Languages=none \
  -o Acquire::IndexTargets::deb::Packages::CompressionTypes=xz
netc after-update
lists=("$T"/var/lib/apt/lists/*_Packages)
[[ -e "${lists[0]}" ]] \
  || die "apt-get update exited 0, and no *_Packages list exists under /var/lib/apt/lists: no mirror was reached"
printf 'KMB-APT-LISTS %s\n' "${#lists[@]}"

# A package apt cannot resolve is the manifest's failure, not the network's:
# found here, before the attempts.
phase apt-resolve
chroot_run "$T" apt-get install -s "${PKGS[@]}" >/dev/null
fetch apt-download apt-get install -y --download-only "${APT_NET[@]}" "${PKGS[@]}"
netc after-download
phase apt-install
chroot_run "$T" apt-get install -y -q --no-download -o Dpkg::Use-Pty=0 "${PKGS[@]}" </dev/null 2>&1 | cat
netc after-install

phase clean
chroot_run "$T" apt-get clean
resolv_link_install "$T"
resolv_link_check "$T"
printf 'KMB-RESOLV ok\n'
rm -rf "$T"/var/lib/apt/lists/* 2>/dev/null || true

# vm-agent reads this once at start and refuses every RUN without it (ADR-043
# §5): one name per line, the manifest's order, read back after the write.
phase runlist
[[ ! -L "$T/etc/katmate" && ! -L "$T/etc/katmate/run-whitelist" ]] \
  || die "the image carries a symlink at /etc/katmate or /etc/katmate/run-whitelist"
printf '%s\n' "${RUNS[@]}" >/tmp/run-whitelist
install -D -m 0644 -o root -g root /tmp/run-whitelist "$T/etc/katmate/run-whitelist"
cmp -s /tmp/run-whitelist "$T/etc/katmate/run-whitelist" \
  || die "read-back: /etc/katmate/run-whitelist in the image differs from the manifest's run list"
[[ "$(stat -c '%u:%g %a' "$T/etc/katmate/run-whitelist")" == "0:0 644" ]] \
  || die "read-back: /etc/katmate/run-whitelist in the image is not root:root 0644"
printf 'KMB-RUNLIST count=%s sha256=%s\n' "${#RUNS[@]}" \
  "$(sha256sum <"$T/etc/katmate/run-whitelist" | cut -d' ' -f1)"

phase pkglist
chroot "$T" dpkg-query -W -f='${Package} ${Version} ${db:Status-Abbrev}\n' | sed 's/^/KMB-PKG /'
printf 'KMB-PKGCOUNT %s\n' "$(chroot "$T" dpkg-query -W -f='.\n' | wc -l)"

phase umount
umount -R "$T"
sync
phase finished
RESULT=OK
printf 'KMB-RESULT OK\n'
exit 0
