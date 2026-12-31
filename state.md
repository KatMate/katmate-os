# State

Early days (everything up to the first public release, session records
included): <https://github.com/KatMate/katmate-os/tree/v0.2.0-alpha2>

**Last updated:** 2026-12-31 · **Milestone:** v0.2 — `v0.2.0-beta3` published (prerelease)

This file is rewritten, not appended, at the end of every session, and stays
under ~50 lines. Permanent material lives in [docs/INVARIANTS.md](docs/INVARIANTS.md),
[docs/DEV-ENV.md](docs/DEV-ENV.md), [docs/OPEN-PROBLEMS.md](docs/OPEN-PROBLEMS.md)
and [docs/DECISIONS.md](docs/DECISIONS.md).

## Current focus

- **`v0.2.0-beta3` is out** (rel4, 2026-12-31, tag on `d9bd896`). Gate B1
  passed on the Cubi: the first boot built web, office and vault by itself in
  3 min 10 s (353 MB), and a cable pulled for a minute was waited out. The
  medium is valid until 2027-04-02 (`iso.sh` refuses from about 2027-02-01).
  `v0.2.0-beta2` failed B1 and stays unpublished.
- **`v0.2.0-beta` stays on GitHub** with a line that its medium expired on
  2026-12-31.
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
  expect stalls · #86 boot messages · #87 no CJK font in the web layer.

## Next steps

1. #85: the installer's release from a URL, first after beta3. Then #86, #87.
2. The ADR-044 decisions session: the list in its notes of 2026-12-05 and
   2026-12-25. Then WG1 again in the final shape, WG2 and WG7.
3. Post-release backlog: per-VM vCPU and memory limits, `make-release.sh`'s
   message for an LV held by `jbd2`.

## Leftovers and waits on the operator

- **MINIS, kept:** `vm_win_w3` (its VARS `vars-w3-e2b.fd` and TPM state are not
  to be reset), `vm_win_w3_usb` (its decoy answer file holds the dev
  passwords), `vm_win_w3_odt`, `vm_app_gw_w2b`, `vm_gw_w3_home`,
  `secrets/w3/`, `/var/lib/katmate-dev/w3/`, `~/katmate-dev/{w2,w3,w3b,w3c,w3d,w3e}/`,
  `~/katmate-iso/dev/`.
- **MINIS, no longer needed, removal waits on the operator:**
  `~/katmate-dev/{cu6/prev,cu7,l71}/`, the beta2 set (`~/release-v0.2.0-beta2/`).
- **To decide:** linger for `host` on MINIS (since 2026-10-01); whether
  [docs/DEV-ENV.md](docs/DEV-ENV.md) keeps the rule that a new release deletes
  the previous one.
