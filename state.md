# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-11-28 · **Milestone:** v0.2 — `v0.2.0-beta` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **cu6 done** (`e5bd14f`): the layer builder as shipped — `katmate-builder@`
  (T3), its T4 helpers, `katmate-vm build`, the slot-06 hold
  ([ADR-043](docs/adr/ADR-043.md), note of 2026-11-28). Gates B2, B3 and B4
  **PASS** on MINIS (operator's rulings, 2026-11-28); B1 (the Cubi) is cu7's.
- **The LAN is renumbered and static only** (2026-11-28; DHCP off): MINIS
  `10.3.1.171` (`ssh host@10.3.1.171`), netVM's uplink `10.3.1.179`, the Acer
  `10.3.1.3` (UTP) and `10.3.1.170` (Wi-Fi). [docs/DEV-ENV.md](docs/DEV-ENV.md), *LAN*.
- MINIS: `7.3.6-hardened1-1`, booted 2026-11-28 13:44:14; `systemctl --failed`
  empty; `qemu-system-x86` 11.1.3, `edk2-ovmf` 202608-1.
- w3 (the Windows spike, 2026-10-30) halted at A5b; its findings are not yet
  in [ADR-044](docs/adr/ADR-044.md). **Windows moves to the release after
  next** (operator, 2026-11-28); the next release is cu6 + cu7.

## Active open problems

Full list: [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md).
- #17 netVM VMM privilege (C1, C2, C3, C5a) · #18 global vsock CID space (C6).
- #21 every stop is a hard termination · #31 GUI ingress not in version
  control · #59 Windows guest's overnight reboot (`ev2.ps1`).
- #63 installer `disk` check · #64 no `panic=` in any product unit.
- #66 release needs a newer `archlinux-keyring`: read 2026-11-28, `core` still
  ships `20260909`, the two keys still expire 2026-12-31; upstream's extension
  (2026-11-23) is in no release yet · #68 the medium's remaining branches.
- #71 no supported way to renew instance deltas after a layer rebuild.
- #72 bash readers drop NUL bytes · #73 build logs not rotated · #74 cu6
  branches not yet run on a host · #75 refused builds stay failed units.

## Next steps

1. cu7: the default layers built on the device at first boot; the release set
   without prebuilt app layers; the installer creating `/etc/katmate/layer/`
   and `/var/log/katmate/builder/`; gate B1 on the Cubi.
2. The release run, once #66 clears.
3. Post-release backlog: #63, #64, #71, per-VM vCPU and memory limits, a
   named UEFI boot entry (`KatMate OS`), `make-release.sh`'s message for an
   LV held by `jbd2`.
4. The Windows arc: w3's findings into ADR-044.
5. Launch daemon (step 3b); `validate-properties.fish`, `katmate-cid` to en_US.

## Leftovers and waits on the operator

- **Guest `vm_win_w1`:** rule `KatMate-RDP-baseline`, the baseline adapter's
  address config, `w2-events.txt`; `rail` admin until `kmadmin` is verified.
- **MINIS, kept by ruling:** w2's gateway LVs, home, deltas, FreeRDP chroot
  and `~/katmate-dev/w2/`; w3's `vm_win_w3p` and its dev tree
  `/var/lib/katmate-dev/w3/`; `~/katmate-dev/cu6/prev/` (until cu7's deploy);
  `~/katmate-iso/dev/`.
- **MINIS, removable now:** `~/katmate-dev/{hs1-prev,rel1,rel2,rel3,fz1}/`,
  fz1's `~/.local/bin/menu-power` and `~/.config/waybar/config.disabled`,
  `/home/host/release-v0.2.0-beta/` (the set is on GitHub; `iso/work/` 1.2 GB).
- **Operator:** ROADMAP candidates; GitHub issues for beta feedback.
