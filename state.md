# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-11-29 · **Milestone:** v0.2 — `v0.2.0-beta` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **cu7 done** (`166f563`): the default layers built on the device at boot
  (`katmate-default-layers.service`), the release set without app layers
  ([ADR-043](docs/adr/ADR-043.md), note of 2026-11-29). Measured on MINIS;
  MINIS is back at its baseline. cu6 (`e5bd14f`, B2–B4 PASS) stands.
- **The release run waits for #66.** It is cu6 + cu7, with gate B1 on the
  Cubi as the release candidate's gate (path P1; operator, 2026-11-29).
- MINIS: `7.3.6-hardened1-1`, `ssh host@10.3.1.171`; the LAN is static only
  ([docs/DEV-ENV.md](docs/DEV-ENV.md), *LAN*).
- **Windows moves to the release after next**; w3's findings are not yet in
  [ADR-044](docs/adr/ADR-044.md).

## Active open problems

Full list: [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md).
- #17 netVM VMM privilege (C1, C2, C3, C5a) · #18 global vsock CID space (C6).
- #21 every stop is a hard termination · #31 GUI ingress not in version
  control · #59 Windows guest's overnight reboot (`ev2.ps1`).
- #63 installer `disk` check · #64 no `panic=` in any product unit.
- #66 release needs a newer `archlinux-keyring` (keys expire 2026-12-31) ·
  #68 the medium's remaining branches.
- #71 no supported way to renew instance deltas after a layer rebuild.
- #72 bash readers drop NUL bytes · #73 build logs not rotated · #74 cu6
  branches not yet run on a host · #75 failed builds stay failed units.

## Next steps

1. The release run with B1 on the Cubi, once #66 clears: it records the
   pool's `Data%` per layer and corrects `LAYER_RESERVE_MB` before publishing
   if office exceeds it.
2. Post-release backlog: #63, #64, #71, per-VM vCPU and memory limits, a
   named UEFI boot entry (`KatMate OS`), `make-release.sh`'s message for an
   LV held by `jbd2`.
3. The Windows arc: w3's findings into ADR-044.
4. Launch daemon (step 3b); `validate-properties.fish`, `katmate-cid` to en_US.

## Leftovers and waits on the operator

- **Guest `vm_win_w1`:** rule `KatMate-RDP-baseline`, the baseline adapter's
  address config, `w2-events.txt`; `rail` admin until `kmadmin` is verified.
- **MINIS, kept by ruling:** w2's gateway LVs, home, deltas, FreeRDP chroot
  and `~/katmate-dev/w2/`; w3's `vm_win_w3p` and its dev tree
  `/var/lib/katmate-dev/w3/`; `~/katmate-dev/cu6/prev/` (until cu7's deploy); `~/katmate-dev/cu7/`
  (until the release run); `~/katmate-iso/dev/`.
- **MINIS, to decide:** linger for `host` (since 2026-10-01; an installed
  host has none).
- **MINIS, removable now:** `~/katmate-dev/{hs1-prev,rel1,rel2,rel3,fz1}/`,
  fz1's `~/.local/bin/menu-power` and `~/.config/waybar/config.disabled`,
  `/home/host/release-v0.2.0-beta/` (the set is on GitHub; `iso/work/` 1.2 GB).
- **Operator:** ROADMAP candidates; GitHub issues for beta feedback.
