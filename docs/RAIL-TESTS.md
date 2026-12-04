# RAIL tests

Test records for Windows application windows via RDP RemoteApp (RAIL,
MS-RDPERP). The plan these tests serve is `ROADMAP.md` § *Windows application
windows via RDP RemoteApp*. Newest first.

## RAIL test w3 — the Windows class, deployed headless (2026-10-30)

**Context:** A spike for [ADR-044](adr/ADR-044.md)'s mechanisms (WG1,
WG3–WG6) on the build/runtime host, by hand; no repository change. It
stopped in Phase A before a domain existed, so no RAIL session was opened.
What the findings mean for ADR-044: its revision note of 2026-12-04.

**Environment:** host kernel `7.2.10-hardened1-3`, systemd 262.1, QEMU
11.1.2, edk2-ovmf 202608-1, swtpm and libtpms 0.10.2, virt-firmware 26.9-1
(added for the spike). Media through read-only loop devices:
- I1: Windows 11 IoT Enterprise LTSC evaluation, en-US, 26100.1742, volume
  id `CESE_X64FREE_EN-US_DV9`, 5060020224 B, SHA-256
  `2cee70bd183df42b92a2e0da08cc2bb7a2a9ce3a3841955a012c0f77aeb3cb29`.
- I3: a multi-edition Windows 11 ISO, sl-SI, WinPE 26100.9711, volume id
  `ESD_ISO` (the Media Creation Tool's form; not otherwise established),
  7087587328 B, SHA-256
  `ca78fd50f47f0c41b8942f41126ccf82f550cc2be474610eb9cc95a70109ca7f`.

The ODT folder with Office downloaded was not on MINIS, so I1 did not run;
I3 ran as Pro, without Office.

**Install VM:** q35 with `smm=on`, `OVMF_CODE.secboot.4m.fd` and a copy of
the w3 VARS template, `tpm-crb` to swtpm, w2's Hyper-V set, `-smp 4 -m 8G`,
`-rtc base=utc`, NVMe at `00:07.0`, the medium and the answer image on two
`ide-cd`, no NIC, no USB, `-vga none -display none -monitor none`, QEMU as
root with the product units' `-sandbox` line, a transient unit with a
120 min ceiling.

**Runs on I3 (Pro)**
- Attempts 1–2 (no display device; then a VGA device and no monitor): one
  core busy, nothing written; stopped at 3 min 04 s and 1 min 27 s.
- D1–D7, with the dev diagnosis drop-in (an HMP monitor; VNC in D1 only);
  none counts for WG1:
  - D1: *"BdsDxe: starting Boot0000 "file cdboot_noprompt.efi" from
    \efi\microsoft\boot\cdboot_noprompt.efi"*, then *"Press any key to boot
    from CD or DVD......"* and *"BdsDxe: No bootable option or device was
    found."*
  - D2: one key over the monitor at the prompt; the answer image was found,
    and a windowsPE disk guard using `findstr` powered the VM off.
  - D3: Setup's error *"0x800700FF – 0x40030"*: the tag-search
    `RunSynchronous` command had exited 255.
  - D4: the answer file without windowsPE commands and in the medium's
    language: the windowsPE pass ran unattended (*"Dokončano: 77%"*,
    14.5 GB written by +211 s); then a black, idle screen, and the guest's
    own power-off at 6 min 09 s.
  - D5–D7: our entry, the DVD entries, then the disk's entry alone; each
    ends in *"The Boot Configuration Data file is missing some required
    information. File: \BCD Error code: 0xc0000034"* and a power-off about a
    minute later.
- The disk after D7, read with userspace tools (mtools, ntfs-3g; no kernel
  mount): GPT with ESP, MSR and the Windows partition; an 8 KB BCD; only
  `$Windows.~BT` on the Windows partition. `setupact.log` ends at
  *"Executing operation: Prepare the recovery image"* and a
  *"DismMountClass::Unmount … commit change"* of `winre.wim`. The hardware
  check logged *"bypassed through regkey: FALSE"*, `UefiSecureBootEnabled:
  1`, `TPMVersion: 2`.

**Pitfalls found**
- 24H2 stages the new OS under `$Windows.~BT\NewOS` during the windowsPE
  pass and moves it into place later.
- WinPE kept the medium's keyboard layout under an answer file naming
  en-US; `wpeutil setkeyboardlayout` did not change it in an open window.
- QEMU's HMP `sendkey altgr-*` does not arrive as AltGr in Windows;
  `ctrl-alt-*` does.
- `virt-fw-vars --append-boot-filepath` writes a short-form path (a bare
  `FilePath` node); the firmware finds the file on the medium itself.

**Not run:** I1 with Office; the run-time boot of I3's domain; A6 and A7;
the rulings of 2026-10-30 (L0–L3); Phase B, `ev2.ps1` (#59) included;
everything in Windows after the windowsPE pass (specialize, OOBE, the deploy
and network scripts, the RDP certificate, the firewall rule, the
allow-list).

## RAIL test w2 — Word through the gateway microVM (2026-10-14/15)

**Context:** First run of the target shape: a Windows 11 IoT Enterprise LTSC
AppVM (Office LTSC 2024) on the build/runtime host, an RDP gateway microVM, a
1:1 link between them, RemoteApp windows to the host through waypipe. Spike
only; no repository change. Measurements, verdict and product items:
[ADR-041](adr/ADR-041.md).

**Environment:** host kernel `7.2.10-hardened1-1`. Gateway: foundation
snapshot + `foot` + FreeRDP 3.32.2 built from upstream source (signature
checked) in a throwaway trixie chroot, SDL3 3.2.10 from trixie, binary
`/opt/freerdp/bin/sdl-freerdp`. Link `10.200.0.2` (gateway) ↔ `10.200.0.1`
(Windows); Windows also on a netVM slot for its uplink. Account `rail`.

**RAIL results**
- Word: main window with its own frame, no licence or sign-in dialog; first
  window ≤ ~1 s after the password Enter, twice. 30-page typing/scrolling,
  Save As, New: *"great"* (operator).
- Channels at run time: ainput, rdpgfx, disp; no rdpdr. Clipboard off
  (`-clipboard`), audio off.
- GFX: RDPGFX v10.7, ClearCodec/Alpha/Progressive; H.264 offered, not used.

**Pitfalls found**
- FreeRDP's RDP8 defaults load `rdpdr`; switched off (`.rdp`:
  `networkautodetect:i:0`, `bandwidthautodetect:i:0`; `-heartbeat
  -multitransport /network:auto`).
- SDL3 dlopens EGL/GLES (`libegl1`, `libgles2`); without them: *"Couldn't
  find matching render driver"*. `ldd` does not show them.
- TOFU on a new host prints *"has changed … Host key verification failed"*
  while it stores the certificate (FreeRDP 3.32.2 text swap).
- Windows rebooted itself overnight and ended the RAIL session; cause open
  ([OPEN-PROBLEMS](OPEN-PROBLEMS.md) #59).

**Launch** (in the gateway's `foot`; w2's M7 line, logging options included,
without its `| tee`; `~/w2.rdp` holds the two `networkautodetect` and
`bandwidthautodetect` lines above)

    SDL_VIDEO_DRIVER=wayland /opt/freerdp/bin/sdl-freerdp ~/w2.rdp /v:10.200.0.1 /u:rail \
        /cert:tofu '/auth-pkg-list:!kerberos' /kbd:layout:0x424 -clipboard /audio-mode:none \
        -heartbeat -multitransport /network:auto /log-level:INFO \
        /log-filters:com.freerdp.channels.rdpgfx.client:DEBUG \
        '/app:program:C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE'

S3.25 added `EGL_LOG_LEVEL=debug` for diagnosis; whether the working window
needed it was not tested.

## RAIL test — Windows 11 Pro + Office LTSC 2024 (2026-10-08)

**Context:** The remote mini PC is a validation testbed only. The goal is to verify RAIL
behavior (FreeRDP client, window integration, Office as a stress test) before implementing
Windows 11 as a local KatMate VM, reached via the gateway microVM as planned in ROADMAP.md.
Findings here inform that implementation; the network setup itself is not the target architecture.

**Environment:** mini PC N95/16 GB, Win11 Pro, IP 10.3.1.101; client `sdl-freerdp3` (Wayland/SDL).

**Windows-side setup**
- RDP server enabled, firewall rule, `TSAppAllowList\fDisabledAllowList=1`, AC standby disabled.
- Dedicated local account `rail` (Remote Desktop Users, SID S-1-5-32-555), no startup clutter.
  Profile created via one-time full-desktop logon + first Word launch (single welcome dialog), then Sign out.

**Office: ODT, reproducible package**
- `C:\odt\config.xml`: ProPlus2024Volume, channel PerpetualVL2024, x64, UI en-us,
  ProofingTools sl-si, excluding OneDrive/Access/Lync, Updates=FALSE, logs in `C:\odt\log`.
- `setup.exe /download` + `/configure`; folder `C:\odt` (Office + config.xml) = offline,
  identical install → basis for the KatMate Windows image.
- Pitfalls: non-ASCII characters in path (č), retail product in VL channel (0-2039), invalid XML.
- Result: Word LTSC 2408 (16.0.17932.21000), unactivated (no KMS/MAK) — not a blocker for RAIL testing.
- LTSC = frozen version → stable baseline for *Protocol tracking*.

**RAIL results**
- Notepad: tab and new window OK, clean log. *File → Open* not yet tested.
- Word: main window, backstage (File → Account), combobox (Office Theme), modal About dialog
  — all OK, correctly positioned in the tiling environment.
- Clipboard (cliprdr) Win → Linux works.
- Clipboard was enabled for this testbed only; channel policy default remains off.

**Open items**
- Keyboard: client sends US layout and overrides the session setting → `/kbd:layout:0x424` (SI), not yet verified.
- Session does not end after the last window closes when the client attaches to an existing session
  with tray apps (hypothesis: hidden/tray windows) → reason for a separate clean `rail` account.
- Still to test: splash screen, ribbon dropdowns/galleries/tooltips, Save As, two documents at once,
  rich-text/image clipboard in both directions, typing responsiveness.

**Launch**

    env SDL_VIDEO_DRIVER=wayland sdl-freerdp3 /v:10.3.1.101 /u:rail /cert:tofu \
        /auth-pkg-list:!kerberos /kbd:layout:0x424 \
        /app:program:'C:\Program Files\Microsoft Office\root\Office16\WINWORD.EXE'
