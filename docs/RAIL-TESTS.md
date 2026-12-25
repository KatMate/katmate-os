# RAIL tests

Test records for Windows application windows via RDP RemoteApp (RAIL,
MS-RDPERP). The plan these tests serve is `ROADMAP.md` § *Windows application
windows via RDP RemoteApp*. Newest first.

## RAIL test w3e — the gateway on `vm_win_w3`'s link (2026-12-05 to 12-25)

**Context:** Phase B of [ADR-044](adr/ADR-044.md)'s spike, by hand, no
repository change. What it means for ADR-044: its revision note of 2026-12-25.

**Environment:** host kernel `7.3.7-hardened1-1`, systemd 262.2, QEMU 11.1.4.
WinVM: w3d's E3 shape (root, transient unit, `-no-reboot`, `UMask=0007`), from
the second boot on with `ICH9-LPC.disable_s3=1` and `disable_s4=1`. Gateway:
w2's layer and FreeRDP 3.32.2 (SDL3), a fresh delta, a 1 GiB home LV, CID 30,
as `host`. Link: a dgram pair in `/run/katmate-dev/w3/link-w3`, `10.200.0.1`
(Windows) and `10.200.0.2`.

| Boot | Start (CET) | End | Windows' record |
|---|---|---|---|
| 1 | 12-11 19:05:49 | asleep (S3) from about 19:21, hard stop 19:39 | next boot: 41, 6008 |
| 2 | 12-11 19:43:44 | by itself after 12.7 s | 1074 `TrustedInstaller.exe`, restart |
| 3 | 12-11 19:55:38 | by itself after 60 min | 1074 `wlms.exe`, shutdown |
| 4 | 12-22 12:32:04 | by itself after 60 min | 1074 `wlms.exe`, shutdown |
| 5 | 12-22 13:42:54 | by itself after 60 min | 1074 `wlms.exe`, shutdown |
| A | 12-25 10:37:25 | `shutdown /s /t 0` as `rail`, Word unsaved | 1074, Winsrv 10001, 6006 |
| B | 12-25 11:07:38 | SIGTERM, Word unsaved | next boot: 41, 6008 |
| C | 12-25 11:30:57 | `shutdown /r /t 0` as `rail`, Word unsaved | 1074, Winsrv 10001, 6006 |
| D | 12-25 11:41:38 | `shutdown /s /t 0` as `rail`, no document | 1074, 6006 |

Every unit ended `Result=success`, exit status 0.

**Measured**
- Boot to TCP 3389, from the unit's start: 7.28, 7.90, 10.02 (boots 1–3),
  7.26 (5), 7.28, 7.26, 8.26 s (A–C). Boot 4's value is lost.
- Certificate: one wrong digit in the pin ends in
  `ERRCONNECT_TLS_CONNECT_FAILED` with no password prompt; the right pin logs
  nothing about the certificate and stores nothing.
- Word, password to window. First launch of a boot: 6–7 s (3), 5 s (A), about
  5 s (B) by stopwatch; 4.34 s (B) and 4.46 s (C) by FreeRDP's log. Later
  launches: under 1 s by stopwatch, 1.13–1.47 s by log. w2's ≤ 1 s was taken
  hours after its boots.
- CPU over 60 s, of one host CPU: WinVM 6.3 % idle and 16.8 % during the
  scroll, gateway 0.1 % and 33.0 % (w2: 7.1, 17.7, 0.1, 34.1).
- Allow-list: Notepad as `rail` is refused, `execResult=0x0003`, no window.
- Stop with an unsaved document (A, C): a black full screen for a moment;
  Windows logged `rail` off 3.3 and 3.5 s after the request, and QEMU ended
  after 12.3 and 7.8 s. No document open (D): 10.1 s.
- After the hard stop (B): no disk check, both volumes clean; Word offered its
  AutoRecover copy of 2 min before the stop, without the line typed after it.
- FreeRDP ended by itself every time, exit code 131: with error info 0x1 when
  Windows ends in order, by a TCP time-out 4.0 s after the hard stop. A logoff
  gives exit code 2.
- Slot side (D): TCP 3389 on `169.254.64.112` gave no answer in 5 s; the
  address resolved to Windows' slot MAC.
- Secure Boot *On*, the TPM present, ready and owned; no swtpm kill.

**w2's overnight restart, explained.** `vm_win_w1`'s logs, read offline:
`MoUsoCoreWorker.exe` restarted Windows for KB5127648 (1074 stamped 22:11:03Z,
two hours slow), then `TrustedInstaller.exe` 36 s after the next start.

**Pitfalls found**
- FreeRDP prints *"The host key … has changed"* and *"no CN found in
  certificate"* for a first contact with a wrong pin; neither is true.
- *Windows PowerShell (x86)* sees another view of `HKLM:\SOFTWARE`; the
  allow-list is read and written from the 64-bit one.
- A `tee` line repeated from the shell history overwrites the earlier log:
  a new file name per line.
- `New-Item -Force` on an existing registry key empties it.
- The evaluation edition without an uplink ends every boot after 60 min.

**Not run:** answering the save question; SIGTERM after an unanswered
shutdown; WG2 and WG7; other ports from the slot side; an install with S3/S4
off; anything on QEMU 11.2.

## RAIL test w3b–w3d — the install path on MINIS (2026-12-04/05)

**Context:** Three spikes for [ADR-044](adr/ADR-044.md)'s open items, by
hand, no repository change. What they mean for ADR-044: its revision note of
2026-12-05. No RAIL session was opened.

**Environment:** host kernel `7.3.7-hardened1-1`, systemd 262.2, QEMU 11.1.4,
edk2-ovmf 202611-1, swtpm and libtpms 0.10.2-2, virt-firmware 26.10-2. Medium
I1 (§ w3), read-only on `/dev/loop0`. The ODT folder from the N95 PC (Office
16.0.17932.21140, en-US only); its `config.xml` also names `VisioProRetail`,
removed from the spike's copies only. Install shape as w3's, with the
answer ISO on `ide-cd`; `kernel.io_uring_disabled` read `1` throughout.

**w3b — `BootNext`, the ODT disk, the debug port (2026-12-04)**
- L0: w3's stall reproduced once (attempt 1's shape). Followed by no stall,
  one run each: isa-debugcon alone (writing 0 B), a serial port with VNC, a
  serial port with no boot entry of ours. A serial port alone, or with an
  HMP socket and no client: one core busy, boot options only at +134 s.
- OVMF's debug port 0x402 wrote 0 B in both documented forms (the package
  README's and `firmware.json`'s).
- L1: `BootNext` = `Boot0000` *"file bootmgr.efi"*, read back after
  `--set-json`, was consumed; the CD prompt timed out, then PXE and HTTP boot
  on both NICs. I1's UEFI El Torito image holds only `\EFI\BOOT\BOOTX64.EFI`.
- One key (fallback): Setup waited on *"Select language settings"*. With the
  en-US WinPE component: *"Windows 11 installation has failed"*;
  `setupact.log` (on the ODT overlay) *"Wiping disk [0]"*, then
  *"ExecuteCurrentOperations reported disk full"*: the ODT `ide-hd` was
  disk 0.
- `snapshot=on`: source opened `O_RDONLY`, overlay an unlinked qcow2 in
  `TMPDIR`, peak 295 MB.

**w3c — the medium as a stick (2026-12-04/05)**
- The stick: MBR, one FAT32 partition `ESD-USB`, I1's 969 files copied
  unmodified, `\odt\` beside them, and a decoy `autounattend.xml`
  (`ComputerName` `DECOY-STICK`); `-drive …,readonly=on` on NVMe `0x8`.
- C2, headless: 0 of 5 reached WinPE in 60 s, one core busy in each; the
  stall without any boot entry of ours.
- C3 (VGA + HMP polled every 10 s, no key): Setup from the firmware's own
  `Boot0004` for the stick. WinPE component with only `WillShowUI Never`:
  *"0x8007000D – 0x40029"*. C3b, full en-US component: **deployed in
  8 min 14.5 s**, Office in 118 s, the CD's answer file applied, 3410
  *"aio failed: Operation not permitted"* (writes to the stick refused).
- C4 (no VGA, no monitor): stalled after the boot manager started, 6045
  sectors read; C4b (VGA, no monitor): the same, after a two-minute firmware
  stall that resumed by itself; C3d (C3b's shape): the boot manager's
  *"Status: 0xc000000d"* at the first boot, then the guest's own power-off.
- D1, the stall read: `CPU 0/KVM` running in guest mode, three vCPUs in
  `kvm_vcpu_block`, the main loop in `ppoll` with a 71 453 s timeout,
  eventfd 6 written every 5 s and never read, two `[io_uring]` descriptors,
  swtpm idle with empty sockets. D2 (no TPM device): stalled in the firmware.

**w3d — io_uring denied (2026-12-05)**
- E0: no sysctl file and no command-line parameter sets the `1`. netVM's
  QEMU held three `[io_uring]` with completed work. Under
  `SystemCallFilter=~io_uring_setup io_uring_enter io_uring_register` QEMU
  holds `[eventpoll]` at the same descriptors and says nothing.
- E1, C2's shape with the filter: **5 of 5 reached WinPE** by +30 s
  (1 083 630 sectors), no core busy.
- E2 (filter, no display device): OOBE completed, `ImageState`
  `IMAGE_STATE_COMPLETE`, then `SetupPlatform.exe /postoobe` never returned
  (stopped at 72 min); no `deploy.log`.
- E2b (filter, `-device VGA,addr=0x1`, no monitor, no key): **deployed in
  6 min 48.4 s**, Office in, `deploy.log` ending *"powering off in 30 s"*.
- E3 (E2b's domain, no display device, `-no-reboot`, the link NIC on a
  dgram pair with no peer bound): TCP 3389 listening 8.8 s after boot; the
  first-boot task logged the certificate (`CN=win_w3`, SHA-256
  `DECD52AF…4933`, bound to RDP-Tcp), Secure Boot on, the TPM owned, and
  powered off at 23.9 s.

**Pitfalls found**
- HMP `screendump` needs a display device (*"There is no console to take a
  screendump from"*).
- `xorriso` refuses a loop device unless named `stdio:`, and
  `-extract_boot_images` writes libisofs's estimated El Torito size (5 GB).
- Guest logs written before `deploy.ps1` sets `RealTimeIsUniversal` run one
  hour behind the host (QEMU's RTC is UTC).

**Not run:** RDP on the link, WG2–WG7, `ev2.ps1` (#59); a repeat of E2 or
E2b; what E2's post-OOBE step waited on; why C3d's boot manager failed.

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
- D1–D7, with the dev diagnosis drop-in: attempt 2's VGA device plus an HMP
  monitor, polled for screendumps (VNC in D1 only); none counts for WG1.
  *[Corrected 2026-12-05: written as "an HMP monitor" alone. The stall's
  cause is in § w3b–w3d.]*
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
- Windows rebooted itself overnight and ended the RAIL session; cause found
  in w3e (Windows Update; § w3e).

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
