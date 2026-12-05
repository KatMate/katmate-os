KatMate OS: a compartmentalized desktop OS — QEMU/KVM MicroVMs on a hardened
Arch host, Debian guests, AF_VSOCK as the only host↔guest channel. Milestone
v0.2, single developer, pre-alpha. `README.md` is the orientation; this file is
the working contract.

**No attribution trailers** (operator ruling, 2026-10-10). Commit messages
carry no `Co-Authored-By:`, `Claude-Session:` or any other attribution or
session trailer, and pull request descriptions carry no "Generated with"
line. This overrides the harness default.

## What this file is

Standing context for a delegated agent session in this repository. It is loaded
automatically; the per-session **brief** is not. The division:

- **This file** — what is always true: machine roles, hard constraints, reading
  order, report contract. **It never contains a task.**
- **The brief** (`~/Claude.assistent/<step>-brief.md`, untracked) — what this session is to do.
- **The report** (`~/Claude.assistent/<step>-report.md`, untracked) — what it did, and where the
  brief was wrong.

**This file routes; it does not restate.** Every fact in this project lives in
exactly one document (`README.md`, *Maintenance rules*). An ADR paraphrased here
would be a second source that drifts — this project's characteristic failure
class, the same shape as a stale BDF or a `networkctl` reporting `routable` and
`offline` together. Where something is stated inline below, it is because the
session must know it *before* it has read anything, not because it matters more.

## The two machines

| | **Acer** (`winterbox`, N4200) | **MINIS** (UM870, Ryzen 7 8745H) |
|---|---|---|
| Role | git source of truth | build + runtime host |
| Tree | `~/katmate-os/` — the repository | `~/katmate-build/` — a synced copy |
| Git / GPG | all commits, all signing | **none, ever** |
| KatMate installed | no | yes — the only live system |
| Build scripts | cannot run: no root LVM, no `vg0`, no thin pool, no `debootstrap` | yes |
| Gates | cannot run | the only place a gate means anything |

**Sync is one-way: Acer → MINIS, `rsync --delete`.** An edit to a tracked file
made on MINIS is removed at the next sync, without a diagnostic.

**Reaching MINIS is not `ssh 10.3.1.171`, and the shell that answers does not run
sh.** The account, the key, and how a bash or sh snippet has to be delivered are
in `docs/DEV-ENV.md`, under *Dev access to MINIS*. A brief that hands you
an `ssh <ip> '…'` one-liner for MINIS is wrong on both counts; read that entry
before you issue the first remote command, whatever the brief says.

**The Acer is not a KatMate host.** It runs no VMs; none of `/etc/katmate`,
`/var/lib/katmate`, `/opt/katmate` exists on it, and `sudo -n` needs a password.
Anything an Acer session produces that belongs at a canonical path is a
**reviewable artefact and a fixture, not live configuration**, and the report
must say so in those words.

## Where the instance set is listed

`host/usr/lib/katmate/katmate-launch` holds no per-instance table: an AppVM
is admitted by its T1 file, its slot is claimed per run by `katmate-alloc`, and
the launcher's desktop entries are generated from the T1 files with
`class = app` and their layers' `RUN` lines by `katmate-generate-menu`, and
rewritten by `katmate-vm create`, `delete` and `menu` into
`/var/lib/katmate/desktop/applications`.
`class = app` instances are named `app_*`. `katmate-vm` creates, provisions and
deletes instances; the installer's instance set is `installer/t1/*.toml.in`,
from which every count and list in `installer/install.sh` derives.
`tools/make-release.sh` carries its own lists. `katmate-launch` checks CID
uniqueness at every launch (`--cid-check`); the validator does not.

## Cloud sessions

A session may also run in a Claude Code **cloud** container: a shallow HTTPS
clone of the GitHub repository on a remote VM. It is a third context, beside
the two machines above, and narrower than either:

- **No Acer, no MINIS, no KVM.** No build, no gate, no instance, no SSH to any
  host of the project. A cloud session works on the tree as text — documents,
  analysis, and later code that builds and tests without a VM. A brief that
  needs MINIS is wrong for a cloud session; that is a divergence, not a task.
- **Commits stay on the session's own `claude/…` branch.** The harness signs
  them with its own SSH key as `Claude <noreply@anthropic.com>`; the
  operator's GPG key never leaves the Acer. The session never writes `main`,
  never force-pushes, and never rewrites a commit it did not make; amending
  its own commit before it is pushed is allowed. Pushing its own branch is
  part of the task and needs no separate ask; every other item in *Ask
  before* still applies.
- **The operator takes the work onto `main` himself**, on the Acer, as one
  squash commit signed with his key. The session's commits never reach `main`;
  the branch is deleted afterwards. The session does not merge, and does not
  ask the operator to merge in the GitHub web interface.
- **The brief is pasted into the session**, not read from `~/`. **The report
  is the session's final message**, under the *Report contract* below, in
  en_US. If the brief asks for a draft pull request and GitHub refuses it, the
  refusal is reported and not worked around; the pushed branch is what the
  orchestrator reviews.
- **The clone is shallow.** History older than the clone's depth is not
  evidence: the oldest commit visible is where the clone stops, not where a
  file began. Fetch more history before making any claim about when something
  was added.
- **Everything else in this file holds unchanged**: reading order, halt before
  the first change, claim discipline, one concern per commit. Token budget
  rules below apply to cloud sessions in full.

## Reading order, before the first change

1. **`state.md`** — current focus, active open problems, next steps, what
   waits on the operator. At most ~50 lines; **rewritten, not appended, at the
   end of every session**. Then
   **`docs/INVARIANTS.md` in full** — where the traps that cost a host reboot
   are written down — and `docs/OPEN-PROBLEMS.md` and `docs/DEV-ENV.md` where
   the brief or a grep hit points. Session records are not in the repository;
   the early days are at the tag `v0.2.0-alpha2`.
2. **The brief.**
3. **The ADRs the brief names**, one file each in `docs/adr/` (index:
   `docs/DECISIONS.md`) — including their
   **revision notes**. Several ADRs have been corrected by later ones, and the
   note *is* the correction; an ADR read without its notes will be read wrong.
4. **The files the brief touches.** Read them. Do not infer a file's contents
   from an ADR that describes it. Where the tree is the subject, the tree has to
   be read — every wrong assertion this project has recorded came from reasoning
   over a description instead of the thing.

   **A grep pattern containing `$` needs `grep -F`, or the `$` escaped.** A `$`
   in mid-pattern is an anchor in a BRE, so that branch is silently
   unsatisfiable: a search for `case "$DERIVED"` reported the marker absent
   while the line was present on HEAD. Only that one alternative of the pattern
   was affected — the others matched — so the search read as partially
   successful rather than as broken. It belongs here and not in a session entry
   because it produces a false negative in exactly the read this list exists to
   make: the one that is supposed to stop the tree being asserted from memory.

`docs/ARCHITECTURE.md` and `docs/SECURITY-MODEL.md` are the frame.
`ROADMAP.md` § *Build order* says which step this is and what it gates.

## Halt before the first change

The read pass ends one of two ways: nothing is wrong, or a numbered list of
divergences goes to the operator and **the session stops there**. It does not
resolve them, and it does not proceed with the part it believes is unaffected.

A divergence is any of: the brief describes the tree wrongly; two documents
disagree; an ADR and the tree disagree; a path the brief names does not exist;
a mechanism the brief assumes has never been observed.

**A disagreement between a document and the tree is a finding, and it is never
resolved silently in either direction.** The ADRs are not automatically right —
step 3a found ADR-030's gate G2 misnamed because `app_web.con` carries no
network device at all. The tree is not automatically right either. The operator
rules; the session records the ruling and moves on.

## Permissions and the classifier

**Permission-classifier refusals** (operator rulings, 2026-09-29 and
2026-10-02). A **refusal** stops *that action*: it is never retried in another
form — a different form of a refused command is evasion, not a workaround.
The session carries on with the work that does not depend on it, names the
refused command and the classifier's reason in the report, and leaves the
action for the operator. A **no-verdict (error)** is an outage, not a refusal:
wait about 30 s and retry the **same** action, up to 5 times, then stop and
report.

**Auto mode is the default, MINIS work included** (operator ruling,
2026-10-02). `~/.claude/settings.json` on the Acer describes MINIS to the
classifier as the operator's trusted dev host. A refusal of a MINIS command is
a finding about those settings, reported as above. **A session never edits
this file**: the classifier refuses it as *Self-Modification*, by design. A
change to `CLAUDE.md` is proposed in the report and committed by the operator.

## What a session may not decide

- **The content of an ADR.** Propose a revision note in the report; do not write
  one into `docs/adr/` — unless the operator authorises a note verbatim,
  in which case the session writes exactly that text and nothing more.
- **Anything in the tier model** (ADR-030, ADR-032): what is T1/T2/T3/T4, where
  it lives, or how the profile is derived. The profile is `f(class, netvm, nic)`
  and there is exactly one path to it. A second path is not a feature.
- **Whether a gate passed.** A gate is passed by observation, quoted verbatim,
  or it is not passed.

**A delegated session is implementation, not architecture.** Architecture
happens in the operator's chat, deliberately separated. A session that finds
itself designing has hit a divergence — halt and report.

Unrequested changes are permitted when they are cheap, loud and **recorded**: a
hard failure added to a preflight is fine, a silently widened rule is not.
Everything the brief did not authorise goes in the report under its own heading,
with the alternatives that were rejected and why.

## Claim discipline

**Never claim what was not run.** The report carries an explicit section naming
what was not executed and is therefore not claimed.

Code written but not executed — rollback paths above all — is marked
**UNVERIFIED**, with where it first executes and which pair of observations
would settle it.

`bash -n`, `fish -n` and `shellcheck` are static checks and are not evidence of
behaviour. Name which one was run.

## Report contract

Written incrementally, from the first action onward, never reconstructed at the
end. In this order:

1. **What changed, file by file** — with the reasoning, and for each non-obvious
   choice the alternative that was rejected.
2. **Verbatim command output** — commits with `%G?`, static checks, behavioural
   checks. Pasted, not summarised.
3. **Artefacts produced outside the repository, in full.** T1 files and anything
   else untracked by design exist for review only here.
4. **Decisions this brief did not authorise.**
5. **Where this brief is wrong** — divergences found *during* the work, distinct
   from the pre-work list already resolved.
6. **What the next session must know** — including every published statement
   this session contradicts, named by document and section.

## Commits

**Few, coarse commits** (operator ruling, 2026-10-10). One commit per
finished unit of work, not per step. The message is one short summary
line; add a body only where a reader of the code would need it.

**Sparse code comments** (operator ruling, 2026-10-10). Comment only what
the code cannot say for itself: a non-obvious reason, a constraint, a
pointer to an ADR. No narration of what the next line does, and no history
of how the code got here.

**Signing and identity.** On the Acer every commit is
`KatMate <git@katmate-os.org>`, GPG-signed (`-S`), key
`3F49AE514562ACD3FF9D6049F8841B7B3D3AB436`. A cloud session's commits are
signed by the harness instead (*Cloud sessions*). Remote
`git@github.com:KatMate/katmate-os.git` (private; primary since 2026-10-03,
Codeberg retired), branch `main` — the only long-lived branch.

**Hygiene.** `git rm`, never `rm`, on a tracked path — and check `git ls-files <path>`,
not `find`, for what is actually tracked. Never `git add -A`, and never stage a
file this session did not write: the operator edits the tree concurrently, and
an unstaged modification in `git status` is usually his.

**Documentation also changes in cloud sessions** (operator ruling, 2026-10-03),
on `claude/…` branches that the operator squash-merges to `main` at any time.
An Acer session therefore assumes `main` may move under it: before its first
commit and before every push it runs `git fetch origin` and, if `origin/main`
is ahead, `git pull --ff-only origin main`. If that is not a fast-forward, it
stops and reports — no rebase, no merge. When the session cannot fetch (the
GitHub key needs the operator's passphrase or agent), it asks the operator to
fetch and report `git rev-parse HEAD origin/main`, or takes `origin/main` from
the orchestrator's check of the server; it never commits on an unconfirmed
`origin/main`.

## Language

Everything in the repository is **en_US** — code, comments, diagnostics, commit
messages, documentation (decided 2026-08-09).

**A delegated session's report is en_US**, and so is everything it writes
into the repository. **Its chat follows the operator:** when he writes in
Slovenian, the session may answer him in Slovenian (operator ruling,
2026-10-16). A report is the input from which en_US repository content is
written, so a Slovenian report inserts a translation step between the
measurement and the record, and translation is where wording drifts.

`tools/validate-properties.fish` and `bin/katmate-cid` are still Slovenian; that
translation is a named open item and its own commit, not something to do in
passing.

## Running things

- Pipe diagnostics through `| cat`. fish's pager makes a stray `q`
  indistinguishable from end of output.
- Build and pipeline scripts are bash (`#!/usr/bin/env bash`); the interactive
  shell is fish. `app_web.con` stays fish deliberately.
- `micro` strips the executable bit on save — `chmod +x` before `git add`, not
  `git update-index --chmod=+x` after.
- Never rsync or copy a kernel build tree with broad `--exclude` patterns:
  `--exclude='vmlinux.*'` eats the source `vmlinux.lds.S`.

## Token budget

Sessions run on a metered budget. Spend it on evidence, not on re-reading.

- **Read surgically.** Locate with `grep -n` / `git grep -n`, then read the
  range (`sed -n 'a,bp'`, Read with offset/limit). `docs/INVARIANTS.md` is
  read in full (reading order); `docs/DEV-ENV.md` and `docs/OPEN-PROBLEMS.md`
  only where the brief or a grep hit points. Never read a whole large file to
  find one thing.
- **Read once.** Do not re-read a file already read in this session unless it
  changed; do not re-read a file after your own edit to "check" it.
- **No subagents** unless the brief asks for one: each starts cold and
  re-reads what you already have.
- **Quote the deciding lines, not whole outputs.** The report contract wants
  verbatim output: paste the lines that settle the claim (summary lines,
  exit codes, the diff hunk), not full logs. Say what was trimmed.
- **Narrate minimally** between tool calls; the report is where reasoning goes.
- **Reuse scratch artefacts** (fixture harness, extracted test scripts) across
  briefs in the same session instead of rebuilding them.
- **Shallow clone stays shallow** unless a claim needs history; then fetch a
  bounded depth.

## On MINIS: what a mistake costs

MINIS holds no valuable data. It holds the only **live state** in the project,
and that state is the instrument every gate is measured with. The cost of a
mistake is a rebuild cycle and a lost measurement — which, under a methodology
of empirics-before-commitment, is the expensive thing.

| Mistake | Cost |
|---|---|
| Editing a tracked file on MINIS | removed at the next `rsync --delete`, silently |
| Committing on MINIS | divergent history; git exists only on the Acer |
| Running `build/netvm.sh` without a reboot since the last one | `jbd2` holds the LV open after **every** build, successful or failed (measured 2026-09-03 and 2026-09-05, on two different boots); `sync` / `udevadm settle` / `dmsetup` do not clear it — **host reboot**, and `lvremove` fails until then. Reboot **before** each build, not after a failure |
| Forcing `lvremove` on a hot LV | do not. Reboot first |
| Killing the QEMU on CID 3 | the machine loses its uplink |
| Suspend during a netVM build | the jbd2 case above. Mask `sleep.target suspend.target hibernate.target hybrid-sleep.target` first; unmask after |
| Booting an instance without `lvchange -K -ay` | RO-frozen thin LVs keep the skip-activation `k` flag permanently; the device node is absent and QEMU fails quietly |
| Trusting a fast `Finished` after an rsync | rsync preserves mtime, so cargo skips the rebuild and you are testing the old binary. Confirm with `strings <bin> \| grep` |
| Leaving a kernel upgrade unbooted | the running kernel's `/usr/lib/modules` tree is gone; the next module load (e.g. `dm-snapshot` at `lvcreate`) fails and costs a host reboot mid-session. Reboot right after the upgrade, or hold the kernel package until a planned reboot |

**Reboot procedure for a netVM build:** `systemctl disable
katmate-sys-driver@netvm` → reboot → stuck-`jbd2` test → `lvchange -an` and
`lvremove vg0/vm_sys_netvm` (no `-f`) → `build/netvm.sh` → `systemctl enable
--now katmate-sys-driver@netvm`. **For a release build**, a second reboot follows
the build, because the build leaves the `jbd2` hold and `tools/make-release.sh`
refuses an open LV; then the stuck-`jbd2` test, `make-release.sh`, and only then
the enable: it refuses a netVM image that has been booted since its build
(`docs/DEV-ENV.md`, *Release run*).

`docs/INVARIANTS.md` carries these with their diagnoses, and
roughly twenty more. It is not background reading.

## Ask before, unless the brief names it explicitly

- Any `lvremove`, `lvchange`, `dmsetup`, `mkfs`, or `qemu-img create` outside a
  build script the brief names.
- Starting or stopping netVM (CID 3), or anything holding a passed-through NIC.
- `git push`, `git rebase`, `git reset --hard`, or any force operation.
- `git stash`, `reset`, `checkout`, `clean` or `restore` on the operator's
  working tree. Never silence a git command (`2>/dev/null; true`, `|| true`).
- Writing under `/etc/katmate/`, `/var/lib/katmate/`, `/opt/katmate/`,
  `/usr/lib/katmate/`. These are the tier directories: what is written there is
  a claim about tier, and the installer may create a T1 file but may never
  overwrite one it did not create in the same run.
- Anything a host reboot would be needed to undo.
