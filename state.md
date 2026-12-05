# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-12-05 · **Milestone:** v0.2 — `v0.2.0-beta` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **rp2 done** (`e5a89f5`): KatMate sets `kernel.io_uring_disabled = 2`
  (`/usr/lib/sysctl.d/90-katmate.conf`) and every QEMU unit refuses to start
  without it ([HOST-CONFIG](docs/HOST-CONFIG.md) § 17). The `2` in the docs
  never held: `linux-hardened` leaves `1`, which admits root, and QEMU ≥ 10.2
  runs its main loop on io_uring ([ADR-004](docs/adr/ADR-004.md)'s note of
  2026-12-05). The value at boot is first observed at MINIS's next reboot.
- **#71 done** (`d058391`, [ADR-045](docs/adr/ADR-045.md), Proposed); R4 open.
- **The release run waits for #66:** cu6 + cu7 + l71 + rp2, gate B1 on the
  Cubi, ADR-045's R4 on MINIS ([docs/DEV-ENV.md](docs/DEV-ENV.md), *Release
  run*).
- **Windows (the release after next):** w3b–w3d in
  [ADR-044](docs/adr/ADR-044.md)'s note of 2026-12-05. The headless stall was
  io_uring; the medium as a stick starts Setup with no key; one headless
  install with a VGA device deployed with Office in 6 min 48 s, and its domain
  boots without one. WG1 not passed. Phase B is next, on `vm_win_w3`.
- MINIS: `7.3.7-hardened1-1`, `ssh host@10.3.1.171`; the LAN is static only
  ([docs/DEV-ENV.md](docs/DEV-ENV.md), *LAN*).

## Active open problems

Full list: [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md).
- #17 netVM VMM privilege (C1, C2, C3, C5a) · #18 global vsock CID space (C6).
- #21 every stop is a hard termination · #31 GUI ingress not in version
  control · #59 Windows guest's overnight reboot (`ev2.ps1`).
- #63 installer `disk` check (closes at B1) · #79 no boot option of its own ·
  #80 a panic reads as a clean stop · #81 `katmate-launch` after a panicked
  start · #82 `crashhelper` segfault in app_web.
- #66 release needs a newer `archlinux-keyring` (keys expire 2026-12-31) ·
  #68 the medium's remaining branches.
- #72–#78 (cu6/cu7 follow-ups: NUL bytes, build logs, unrun branches, failed
  units, `delete` and its projection, refusal text, netVM agent lint).

## Next steps

1. Phase B with the operator at MINIS: `ev2.ps1` (#59), the gateway on
   `vm_win_w3`'s link with the certificate pinned, WG6, the allow-list, WG3,
   WG5, WG4.
2. The ADR-044 decisions session: the stick, the language, a display device in
   `win-install`, the success test, the passwords in Panther, DHCP for the
   slot.
3. The release run, once #66 clears.
4. Post-release backlog: per-VM vCPU and memory limits, `make-release.sh`'s
   message for an LV held by `jbd2`.

## Leftovers and waits on the operator

- **Guest `vm_win_w1`:** rule `KatMate-RDP-baseline`, the baseline adapter's
  address config, `w2-events.txt`; `rail` admin until `kmadmin` is verified.
- **MINIS, kept:** w2's gateway LVs, home, deltas, FreeRDP chroot and
  `~/katmate-dev/w2/`; `vm_win_w3` (E2b's domain: its VARS `vars-w3-e2b.fd`
  and TPM state are not to be reset), `vm_win_w3_usb` (the stick; its decoy
  answer file holds the dev passwords), `vm_win_w3_odt`, `vm_win_w3p` with
  `ans-w3p.*` and `secrets/w3p/`, `secrets/w3/{admin,rail}.pw`, the dev trees
  `/var/lib/katmate-dev/w3/` and `~/katmate-dev/w3{,b,c,d}/`;
  `~/katmate-dev/cu6/prev/`, `cu7/`, `l71/` (until the release run);
  `~/katmate-iso/dev/`.
- **MINIS, removable now:** `~/katmate-dev/rp2/`; whatever remains of
  `~/katmate-dev/{hs1-prev,rel1,rel2,rel3,fz1,rp1}/`,
  `/home/host/release-v0.2.0-beta/`, and fz1's `~/.local/bin/menu-power` and
  `~/.config/waybar/config.disabled`.
- **MINIS, to decide:** linger for `host` (since 2026-10-01).
- **Operator:** ROADMAP candidates; GitHub issues for beta feedback.
