# Security policy

KatMate OS is a prerelease by a single developer and is not ready for
production use. Vulnerability reports are welcome and are handled on a
best-effort basis.

## Supported versions

Only the latest release and the `main` branch. A fix ships in the next release;
older releases are not patched.

## Reporting a vulnerability

**Do not open a public issue or discussion for a vulnerability.** Use one of:

1. **GitHub, preferred:** [report it privately](https://github.com/KatMate/katmate-os/security/advisories/new).
   Only you and the project can see the report.
2. **Email:** the contact address is on [katmate-os.org](https://katmate-os.org).
   Encrypt to the project key,
   [installer/katmate-release.asc](installer/katmate-release.asc), fingerprint
   `3F49 AE51 4562 ACD3 FF9D  6049 F884 1B7B 3D3A B436`.

Please include:

- the release tag or commit;
- the boundary that is crossed: guest to host, guest to guest, guest to netVM,
  or network to netVM;
- the steps or a proof of concept, and what an attacker gains;
- the machine, if the problem depends on hardware.

## Scope

The threat model in [docs/SECURITY-MODEL.md](docs/SECURITY-MODEL.md) says what
KatMate OS defends against and what it does not.

- **Already known:** the *Known gaps* in that document and the *Known
  limitations* in [README.md](README.md). A report is still useful if one of
  them is worse than described.
- **Upstream:** a bug in QEMU, the Linux kernel, or an Arch or Debian package
  belongs to that project, unless KatMate's configuration is what exposes it.

## What to expect

There is no guaranteed response time and no bug bounty. Please agree on a
publication date in the report before you disclose the problem. You are credited
in the advisory if you want to be.
