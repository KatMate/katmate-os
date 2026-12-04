# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-12-04 · **Milestone:** v0.2 — `v0.2.0-beta` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **rp1 done** (`3b5b689`): `panic=-1` on the AppVM units, `-no-reboot` and
  `panic=-1` on `katmate-sys-driver@`; #64 closed (P1–P5 on MINIS). The
  installer refuses a desktop user in `disk` (#63, closes at B1). #79 is
  firmware-specific (the Cubi's AMI puts `UEFI OS` first at every POST):
  left as is, by ruling.
- **#71 done** (`d058391`, [ADR-045](docs/adr/ADR-045.md), Proposed): layers
  rebuilt into the other of two generations (`katmate-vm build --rebuild`),
  instances renewed (`katmate-vm renew`), a start-path backing check. R1–R3
  and R5 PASS on MINIS; R4 open. cu6 and cu7 stand.
- **The release run waits for #66.** It is cu6 + cu7 + l71, with gate B1 on
  the Cubi as the release candidate's gate (path P1) and ADR-045's R4 on
  MINIS ([docs/DEV-ENV.md](docs/DEV-ENV.md), *Release run*, step 2 item 4).
- **The host-side layer builder and update orchestrator removed** (rm1,
  ADR-045's deferred removal); open problems #26 and #57 closed with them.
- MINIS: `7.3.7-hardened1-1`, `ssh host@10.3.1.171`; the LAN is static only
  ([docs/DEV-ENV.md](docs/DEV-ENV.md), *LAN*).
- **Windows moves to the release after next.** w3's findings and four
  rulings are in [ADR-044](docs/adr/ADR-044.md)'s note of 2026-12-04; WG1
  not taken, no domain installed.

## Active open problems

Full list: [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md).
- #17 netVM VMM privilege (C1, C2, C3, C5a) · #18 global vsock CID space (C6).
- #21 every stop is a hard termination · #31 GUI ingress not in version
  control · #59 Windows guest's overnight reboot (`ev2.ps1`).
- #63 installer `disk` check (in the tree; closes at B1) · #79 no boot
  option of its own · #80 a panic reads as a clean stop · #81
  `katmate-launch` after a panicked start.
- #66 release needs a newer `archlinux-keyring` (keys expire 2026-12-31) ·
  #68 the medium's remaining branches.
- #72 bash readers drop NUL bytes · #73 build logs not rotated · #74 cu6
  branches not yet run on a host · #75 failed builds stay failed units.
- #76 `delete` leaves the projection · #77 refusals quote the last stderr
  line · #78 netVM agent lint.

## Next steps

1. The release run, once #66 clears, with B1 on the Cubi and ADR-045's R4 on
   MINIS; it records the pool's `Data%` per layer and corrects
   `LAYER_RESERVE_MB` before publishing if office exceeds it.
2. Post-release backlog: per-VM vCPU and memory limits, `make-release.sh`'s
   message for an LV held by `jbd2`.
3. The Windows arc: a w3b spike for ADR-044's open items (the rulings of
   2026-10-30, the NICs at deploy, the language left to the medium); then
   the key-prompt, headless and ODT decisions.

## Leftovers and waits on the operator

- **Guest `vm_win_w1`:** rule `KatMate-RDP-baseline`, the baseline adapter's
  address config, `w2-events.txt`; `rail` admin until `kmadmin` is verified.
- **MINIS, kept by ruling:** w2's gateway LVs, home, deltas, FreeRDP chroot
  and `~/katmate-dev/w2/`; w3's `vm_win_w3p` and its dev tree
  `/var/lib/katmate-dev/w3/`; `~/katmate-dev/cu6/prev/` (until cu7's deploy);
  `~/katmate-dev/cu7/` and `~/katmate-dev/l71/` (until the release run);
  `~/katmate-iso/dev/`.
- **MINIS, to decide:** linger for `host` (since 2026-10-01; an installed
  host has none).
- **MINIS, removable now:** `~/katmate-dev/{hs1-prev,rel1,rel2,rel3,fz1,rp1}/`,
  fz1's `~/.local/bin/menu-power` and `~/.config/waybar/config.disabled`,
  `/home/host/release-v0.2.0-beta/` (the set is on GitHub; `iso/work/` 1.2 GB).
- **Operator:** ROADMAP candidates; GitHub issues for beta feedback.
