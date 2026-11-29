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
    "$(</sys/class/net/$NIC/statistics/rx_bytes)" "$(</sys/class/net/$NIC/statistics/tx_bytes)"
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

# --- build: app-layer.sh's steps, against vdb --------------------------------
phase mount
mkdir -p "$T"
mount -t ext4 /dev/vdb "$T"
mount -t proc proc "$T/proc"
mount -t sysfs sys "$T/sys"
mount --rbind /dev "$T/dev"
mount --make-rslave "$T/dev"
resolv_link_check "$T"
cp /run/resolv.conf "$T/run/resolv.conf"

netc before-update
phase apt-update
rc=0
chroot_run "$T" apt-get update || rc=$?
netc after-update
printf 'KMB-APT-UPDATE rc=%s\n' "$rc"
(( rc == 0 )) || exit "$rc"
# apt-get update can exit 0 with no mirror reached. The foundation ships its
# lists empty, so a Packages list here was fetched by this build; without one
# the failure is apt-update's, the network phase katmate-default-layers stops
# on (cu7b ruling P3).
lists=("$T"/var/lib/apt/lists/*_Packages)
[[ -e "${lists[0]}" ]] \
  || die "apt-get update exited 0, and no *_Packages list exists under /var/lib/apt/lists: no mirror was reached"
printf 'KMB-APT-LISTS %s\n' "${#lists[@]}"
phase apt-install
chroot_run "$T" apt-get install -y "${PKGS[@]}"
netc after-install

phase clean
chroot_run "$T" apt-get clean
resolv_link_install "$T"
resolv_link_check "$T"
printf 'KMB-RESOLV ok\n'
rm -rf "$T"/var/lib/apt/lists/* 2>/dev/null || true

# vm-agent reads this once at start and refuses every RUN without it (ADR-043
# §5): one name per line, the manifest's order. Transcribed from
# build/app-layer.sh, read back the same way.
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
