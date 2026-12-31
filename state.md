# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-12-31 · **Milestone:** v0.2 — `v0.2.0-beta` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **The release run of `v0.2.0-beta3`** (rel4). `v0.2.0-beta2` was built on
  2026-12-25 and failed gate B1 on the Cubi on 2026-12-30: the first boot built
  before netVM had an uplink, and a stalled download froze a build for 20
  minutes. It stays unpublished. The fixes are on `main`
  ([ADR-043](docs/adr/ADR-043.md)'s note of 2026-12-30): the builder waits for
  the network, bounds and resumes its downloads, and is stopped from the host.
- **The beta's medium stops installing on 2026-12-31.** A medium built now is
  valid until 2027-04-02 (`iso.sh` refuses from about 2027-02-01).
- **Windows (the release after next):** w3e closed Phase B on `vm_win_w3`
  ([ADR-044](docs/adr/ADR-044.md)'s note of 2026-12-25). RDP on the link, the
  pinned certificate, the allow-list and the inbox devices hold. The stop does
  not: Windows goes on after about 3 s without an answer.
- **MINIS:** `7.3.11-hardened1-1`, QEMU 11.2.0, systemd 263;
  `ssh host@10.3.1.171`; the LAN is static only
  ([docs/DEV-ENV.md](docs/DEV-ENV.md), *LAN*).

## Active open problems

Full list: [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md).
- #17 netVM VMM privilege · #18 global vsock CID space · #21 every stop is a
  hard termination · #31 GUI ingress not in version control.
- #60 katmate-init: no link-only address, no form without `/home`.
- #68 the medium's remaining branches · #72–#82 follow-ups · #83 four failed
  TPM units on systemd 263 · #84 console floods · #85 downloads that do not
  expect stalls.

## Next steps

1. The release run ([docs/DEV-ENV.md](docs/DEV-ENV.md), *Release run*), then gate
   B1 on the Cubi, then publishing. After it, #85: the installer's release from
   a URL.
2. The ADR-044 decisions session: the list in its notes of 2026-12-05 and
   2026-12-25. Then WG1 again in the final shape, WG2 and WG7.
3. Post-release backlog: per-VM vCPU and memory limits, `make-release.sh`'s
   message for an LV held by `jbd2`.

## Leftovers and waits on the operator

- **MINIS, kept:** `vm_win_w3` (its VARS `vars-w3-e2b.fd` and TPM state are not
  to be reset), `vm_win_w3_usb` (its decoy answer file holds the dev
  passwords), `vm_win_w3_odt`, `vm_app_gw_w2b`, `vm_gw_w3_home`,
  `secrets/w3/`, `/var/lib/katmate-dev/w3/`, `~/katmate-dev/{w2,w3,w3b,w3c,w3d,w3e}/`;
  `~/katmate-dev/{cu6/prev,cu7,l71}/` until beta3 is out; `~/katmate-iso/dev/`;
  the beta2 set (`~/release-v0.2.0-beta2/`) until beta3 passes B1.
- **MINIS, to decide:** linger for `host` (since 2026-10-01).
