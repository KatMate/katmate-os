# Dev environment: live state (MINIS/UM870)

Condensed 2026-10-10; the full text before this pass is at
<https://github.com/KatMate/katmate-os/blob/a92b3ef/docs/DEV-ENV.md>.
Current facts only, each with the date it was last read; report files cited
(`*-report.md`) are outside the repository. Nothing here is product
configuration.

**CID map (authoritative, ADR-022).** `2` host · `3–19` sysVMs (3 = primary
netVM) · `20–99` fixed persistent AppVMs · `≥100` disposable pool. Applied
2026-08-02 in `app_web.con` (5 → 21), ADR-015, ADR-017 and
`tools/validate-properties.fish`. Allocated: netVM 3, `app_web` 21,
`app_personal` 22, `app_work` 23, `app_vault` 24, `app_sandbox` 25.

- **Host** (Arch): Ryzen 7 8745H, AMD-Vi + vfio. `vg0`: `root` 100G, `swap` 12G,
  `vm_pool` thin pool. Kernel `7.3.7-hardened1-1`, booted 2026-12-04 10:10:37
  (read 2026-12-04, rp1); a stock Arch kernel is also installed (`7.2.9-arch1-1`
  tree in `/usr/lib/modules` on 2026-10-14, not re-read). `systemctl --failed`
  is empty (2026-11-28). `qemu-system-x86` 11.1.3, `edk2-ovmf` 202608-1.
  Guest microVM kernel `6.12.87` at `/home/host/katmate-kernels/`
  (monolithic, `-kernel`). nft input drop; SSH open (open problem #4).
  - **NICs:** the RTL8125 (`01:00.0`) is bound to `vfio-pci` at boot and belongs
    to netVM; `vfio` group + udev rule, `host` a member. Host uplink: USB-NIC
    r8152 `enp195s0f3u1u1`, MAC `00:e0:4c:39:61:b8`, `10.3.1.171/24` since
    2026-11-28 (was `10.3.1.3`; a bare `ip addr` from `~/host_lan_up.sh`,
    volatile, not a persistent profile: HOST-CONFIG § 2 stands).
  - **Egress:** wg-quick policy routing (table 51820) sends the host's own
    traffic, IPv4 and IPv6, into `proton`, not the main table and not netVM.
    Host IPv6 is off permanently (R97): `proton.conf`'s `PostUp` adds `ip -6
    rule add pref 100 unreachable`, `PreDown` removes it. The unit
    `wg-quick@proton` is `disabled` and `inactive` (read 2026-10-23, rel2):
    after every reboot the operator brings the host network, the tunnel
    (wg-quick's rules 32764/32765) and sshd up by hand, so nothing on MINIS is
    reachable over ssh until he has. Removing the `/etc/gai.conf` line is the
    operator's.
  - **Dev packages allowed** (R112): `conntrack-tools 1.4.9-1`, `strace 7.2-1`.
    `nf_conntrack_netlink` is loaded, cause unknown.
  - `host` is in `kvm`, `disk`, `hugepages`, `vfio`. Hugepages: see netVM,
    *Host configuration after the installer merge*.
  - **Linger is enabled for `host`** (since 2026-10-01), so its user manager
    outlives a logout. The repository sets no linger, so an installed host
    has none: its user manager starts at login, which changes what a
    user unit sees at login (*The default-layers unit*, below). Whether MINIS
    keeps it is the operator's to decide.

- **LAN** (operator, 2026-11-28). The segment `10.3.1.0/24` is static only;
  DHCP on the router is off. Router `10.3.1.1`, whose admin page answers only
  from `10.3.1.3`; printer `10.3.1.22`; Wi-Fi AP `10.3.1.254`. The KatMate
  addresses: MINIS dom0 `10.3.1.171`, netVM's uplink `10.3.1.179`, the Acer
  `10.3.1.3` (UTP) and `10.3.1.170` (Wi-Fi). Earlier that day the Acer's
  hand-set UTP address `10.3.1.172` collided with netVM's uplink; the Acer's
  route to MINIS then went to a dead `enp1s0`, and ssh timed out (15:56–17:14).
  Since the renumbering networkd manages `enp1s0` and drops its address when
  the carrier is lost.

- **Dev access to MINIS (dev-only; goes out with open problem #4).**
  `ssh host@10.3.1.171`, publickey only; the Acer (`winterbox`) holds the key.
  The Acer: UTP `enp1s0` `10.3.1.3/24` via
  `/etc/systemd/network/30-utp.network` (route metric 100), Wi-Fi `wlan0`
  `10.3.1.170/24` via `40-wifi.network` (metric 600); DNS `10.2.0.1` (Proton),
  no longer `10.3.1.100`. `sudo -n` is passwordless via
  `/etc/sudoers.d/katmate-dev`.
  - **Every `systemctl` on a KatMate unit goes through `sudo -n`**; otherwise
    polkit refuses at D-Bus before the unit is reached, which measures nothing.
  - **The login shell is fish**, so `ssh host@10.3.1.171 '…'` with sh syntax
    dies. The operator may pipe `bash -s <<'EOF'`; a delegated agent may not
    (the classifier refuses it as `curl | sh`): it writes a script, `scp`s it
    and runs it there, which also leaves a hashable record.
    `.claude/settings.local.json` carries the target as configuration.
  - **Permission mode:** auto mode (operator ruling 2026-09-27). On a
    classifier refusal the session stops, reports the exact command and waits;
    it never retries in another form. The operator may switch a session to
    Manual (as for f12-impl-B: an Edit to `docs/DECISIONS.md` and an ssh/scp
    call were refused in auto).
  - **rsync form of record**, dry run (`-an --itemize-changes`) first:
    `rsync -a --delete --exclude=.git/ --exclude=trixie-build/ --exclude=out/
    --exclude=agent/target/ --exclude=git-cli.txt ~/katmate-os/
    host@10.3.1.171:/home/host/katmate-build/`. Without these excludes,
    `--delete` removes MINIS's build outputs.
  - **Build launch form:** a netVM build runs as a transient `systemd-run` unit
    started through `sudo -n bash`, so an ssh drop cannot kill it; followed by
    journal and log file. It has no `HOME` (`docs/INVARIANTS.md`).

- **foundation** (`vm_tpl_foundation`, thin RO): katmate-init is
  `/usr/sbin/init`, systemd's binary diverted to `/usr/sbin/init.systemd`
  (#36); `systemd`, `systemd-sysv`, `dbus`, `dbus-daemon` installed as
  dependency debt, not PID 1 (#35); `foundation.meta` carries
  `KERNEL_PROVENANCE=recorded`. Rebuilt 2026-09-26 (from `5d32dd0`),
  2026-09-29 (from `647a380`) and since; the current layer is in netVM,
  *Layers and LVs*.

- **netVM** (CID 3; Debian trixie, q35; sysVM class, ADR-021; driver domain,
  ADR-022). `vm_sys_netvm`, linear RW 4G, built by `build/netvm.sh`, run by
  the tracked `katmate-sys-driver@netvm.service` with the ADR-035 slot pool
  folded in (`a36bdb2`, R9 comment `70b08c7`); `katmate-pool@netvm` is
  `not-found`, and the netinst pet and `net-sys.con` are retired. Control path
  live-gated (ADR-024, ADR-025).
  - **Image:** the `v0.2.0-beta` release build (rel2):
    `NETVM_BUILT=2026-10-23T18:41:15Z`, guest kernel `6.12.113+deb13-amd64`,
    `NETVM_ROOT_UNLOCKED=no` (no `KATMATE_DEV_ROOT_HASH`), `out/netvm-agent`
    `4777e63b…`. Exported unbooted; booted since by the enable, so
    `tools/make-release.sh` now refuses it: a release needs a fresh, unbooted
    build.
  - **Running** (last read 2026-10-24, rel2): MainPID `5087`, `NRestarts=0`,
    since 2026-10-24 14:39:28 CEST. No `jbd2` hold on `vm_sys_netvm` (no build
    this boot), so no reboot is due before the next `netvm.sh` unless
    something mounts it.
  - **Uplink:** `uplink0` by `60-katmate-uplink.link` on
    `Path=pci-0000:00:04.0` (R3, R6), MAC `38:05:25:34:7c:47`, static
    `10.3.1.179/24` since 2026-11-28 (was `10.3.1.172`), gateway and resolver
    `10.3.1.1`, from the T1 `/etc/katmate/vm/netvm.d/uplink` (changed
    2026-11-28, hash not read); removing it returns netVM to DHCP (dhcpcd,
    `allowinterfaces uplink0`), which the LAN no longer serves. Config disk at
    `0x15` (`/run/katmate/cfgdisk/netvm.img`, changed 2026-11-28, read-only).
    **The LAN run is UTP-5:** 100 Mbit/s is the ceiling; the driver reports 1 Gbps at carrier
    and downshifts within milliseconds, so read the speed a few seconds later.
  - **In the guest:** dnsmasq answers DNS on the slots (R5, R17, R18; G4);
    networkd disabled; nftables with `slot_guard` (R49, R50, rule 18) and
    `katmate-ip-forward`; `rp_filter` explicit (R51 in R57's form). The dbus
    daemon is absent, `libdbus-1-3` present (ADR-037). No WireGuard (R20); a
    VPN is a post-install option via the config disk (R8), not implemented.
    The unit passes `ipv6.disable=1` (since `6023a86`).
  - **Slots:** sixteen `dgram` slots, `/run/katmate/link/netvm/00`…`0f` from the
    unit's `RuntimeDirectory=`, preserved across restarts; `ExecStopPost=`
    unlinks the `netvm` nodes. Slot `k` peers at `10.100.1.(16+k)`, gateway
    `10.100.1.1/32`. NETCFG client: `ping-client` (vsock CID 3, port 1025,
    `netcfg-add <cid> <link_id> <mac> <peer> <metric>`, `netcfg-remove`).
  - **Console:** per session only, in `/run` (R1, R9): the drop-in
    `90-dev-monitor.conf` (`b44de3a9…`), the FIFO and `km-console-holder`; a
    reboot removes all three. Left logged out (R94).
  - **Layers and LVs** (2026-10-23, rel2, from `v0.2.0-beta` at `690c48d`):
    `vm_tpl_foundation` (`BUILD_DATE=2026-10-23T17:45:41Z`) → `vm_app_web`
    (`APP_BUILT=…17:48:31Z`), `vm_app_office` (`…17:51:53Z`), `vm_app_vault`
    (`…17:53:09Z`); vm-agent `1d5d2bba…`. These are the images the release
    ships. The five instance deltas were renewed over them on 2026-10-24
    (`root:root 0644`, 10 GiB; #71). LVs: `root`, `swap`, the four layers,
    `vm_app_web_home` (linear), `vm_app_personal_home`, `vm_app_work_home`,
    `vm_app_vault_home`, `vm_app_sandbox_home` (thin), `vm_sys_netvm`,
    `vm_pool`, and w2's `vm_app_gw_w2`, `vm_app_gw_w2b`, `vm_gw_w2_home`.
    **Rebuild and renew** (ADR-045, `d058391`, 2026-11-30): a layer has at
    most two generations, A `vm_app_<layer>` and B `vm_app_<layer>.b`; its
    meta names the current one. These three layers' metas name generation A.
    `sudo katmate-vm build --rebuild <layer>` builds into the other
    generation and switches the meta; every instance on the layer is then
    refused at start until `sudo katmate-vm renew <name>`, which makes a new
    delta over the current generation and keeps T1 and the home.
  - **Host configuration after the installer merge** (2026-10-05, `49a172d`;
    the operator's statement, not read on MINIS): `/etc/sysctl.d/hugepages.conf`
    (6144 pages, R126) is removed, as both AppVM templates use
    `memory-backend-memfd` (**UNVERIFIED** until all four AppVMs launch with
    `HugePages_Total` 0); `/etc/systemd/system/katmate-sys-driver@.service.d/10-cpu.conf`
    sets `KM_CPU_FLAGS=,topoext=on` by hand (effect needs `daemon-reload` and a
    netVM restart, not stated); `host/usr` re-synced at `49a172d`, and the
    hash-first check against it is the next session's first action. Deltas stay
    `host:host`, T1 files hand-installed.

- **app_web** (CID 21; slot and `LINK_ID` are claimed per run by
  `katmate-alloc`, the first `LINK_ID` 1000): routed T1 (`be542506…`,
  `identity = false` with its NEEDS REVIEW comment); delta
  `/var/lib/katmate/instances/app_web.qcow2` (renamed from `test_web.qcow2`,
  R69) on `vm_app_web`; home `vm_app_web_home`, 10G ext4, **linear**, which
  disagrees with ADR-010's thin home LV (finding, `ai1-report.md` § 5); no
  label, `user/` `1000:1000 0700`. Layer: firefox-esr, foot, pcmanfm;
  `run nautilus` is refused. Run by `katmate-app-routed@app_web`; ADR-037's
  and ADR-038's gates were taken on it (init with R91). `app_web.con` must
  not run beside the unit, and its argv has no network device.

- **app_personal** (CID 22; `ai1`, 2026-10-02).
  `class = app`, `manifest = web`, `netvm = netvm`, `persistence = persistent`,
  `identity = true` (ADR-014's `personal`), `disposable = false`, `mem = "2G"`,
  `vcpus = 2`.
  - **T1** `/etc/katmate/vm/app_personal.toml`, `root:root 0644`, `042750bf…`,
    staged in the Acer's ignored `local/etc/katmate/vm/`.
  - **Delta** `/var/lib/katmate/instances/app_personal.qcow2`, `host:host 0644`,
    as `host`: `qemu-img create -f qcow2 -F raw -b /dev/vg0/vm_app_web <delta>
    10G`, then `chmod 0644`.
  - **Home LV, the form of record** (ruling of 2026-10-02):
    `lvcreate -V 10G -T vg0/vm_pool -n vm_<instance>_home` (`10G` is the
    default; `katmate-vm create --home-size` chooses another size); read
    `lvs -o lv_name,lv_attr,pool_lv` (active, no `k`); `mkfs.ext4` with
    defaults; mount; `install -d -o 1000 -g 1000 -m 0700 <mnt>/user`; umount.
  - Booted by `katmate-app-routed@app_personal` (`km.ip=10.100.1.18`). The
    `/run` owner is written per start and gone after a reboot. Per-instance
    values: `docs/PARAMETERS.md`.

- **app_work** (CID 23; `ai3`, R128). As
  `app_personal`, with `manifest = office`.
  - **T1** `/etc/katmate/vm/app_work.toml`, `root:root 0644`, `bd7f7acc…`.
  - **Delta** `/var/lib/katmate/instances/app_work.qcow2` on
    `/dev/vg0/vm_app_office`; **home** `vm_app_work_home` in the form of record
    (holds the operator's `user/test.odt`).
  - **`office` layer:** foundation plus LibreOffice Writer, Calc, Impress
    (GTK3), foot, pcmanfm; no JRE; RUN target `/usr/bin/libreoffice`.
  - Booted by `katmate-app-routed@app_work` (`km.ip=10.100.1.19`). Values:
    `docs/PARAMETERS.md`.

- **app_vault** (CID 24, no slot, no `LINK_ID`, no owner; `ai4`, R137).
  `manifest = vault`, `netvm = ""` (derives `app-offline`), `identity = false`,
  otherwise as `app_personal`. The June 2026 build-only layer is gone; its
  nautilus → pcmanfm change is `adc217f`, and keepassxc was on the
  compile-time RUN whitelist from `af6e9d3` (R130). Since cu2 the list is the
  layer's `run` (ADR-043 §5); the layer rebuilt in cu2 (2026-10-18) carries
  `RUN=keepassxc foot pcmanfm` in its meta and the same list in
  `/etc/katmate/run-whitelist`.
  - **Unit** `katmate-app-offline@app_vault` (R135): no network device,
    `km.name=app_vault`, the home drive.
  - **T1** `/etc/katmate/vm/app_vault.toml`, `root:root 0644`, `675a2614…`.
    **Delta** `/var/lib/katmate/instances/app_vault.qcow2` on
    `/dev/vg0/vm_app_vault`; **home** `vm_app_vault_home` (holds
    `user/test.kdbx`).
  - **`vault` layer** (`manifests/vault.toml`, then `vault.list`): foundation plus keepassxc,
    `qtwayland5`, foot, pcmanfm. RUN `keepassxc` opens a window since vm-agent
    sets the Qt platform (R146; R139 and R140 tests). Values:
    `docs/PARAMETERS.md`.

- **Host GUI ingress (`waypipe-client`, user unit).** The unit files live only
  on MINIS, in `~/.config/systemd/user/`, untracked (#31). `ExecStart` is
  `/opt/katmate/bin/waypipe`; `waypipe-client.socket` (a TCP `[::]:1024`
  listener) is disabled; vsock `*:1024` listens; the distro `waypipe` is
  removed from the host. Two dangling `waypipe-client@1024.service` symlinks
  remain (#42). Requirement: `docs/HOST-CONFIG.md` § 11.

- **The launcher and the menu (from 2026-10-03, `ai6`; R150–R158).**
  - **`/usr/lib/katmate/katmate-launch`** `root:root 0755` (T4, the launch
    daemon's alpha precursor; ADR-029's notes of 2026-10-03 and 2026-10-18).
    `katmate-launch <instance> <app>` | `--stop <instance>` | `--stop-all` |
    `--cid-check`, as root only. Exit 0 done, 1 refused or failed, 2 usage. Journal:
    `journalctl -t katmate-launch`. It does not start netVM.
  - **`/usr/lib/katmate/ping-client`** `root:root 0755`, `c073dccf…` (rel2,
    `v0.2.0-beta`), a copy of `~/katmate-build/agent/target/release/ping-client`.
    `katmate-alloc` and `katmate-vm` below were rebuilt in the same run,
    byte-identical to the ones installed before.
  - **`/usr/lib/katmate/katmate-alloc`** `root:root 0755` (cu3), a copy of
    `~/katmate-build/agent/target/release/katmate-alloc`.
  - **`/usr/lib/katmate/katmate-vm`** `root:root 0755` (cu4), a copy of
    `~/katmate-build/agent/target/release/katmate-vm`. `create <name> --layer
    <layer> [--home-size <n>G]` | `status [<name>]` | `delete <name> [--purge]` | `provision
    <name>` | `menu`, as root only; `class = app` names are `app_*`. Homes and deltas
    are made with `katmate-vm create`, not by hand. `menu` (cu5) regenerates
    the launcher's entries; `create` and `delete` do it themselves, under the
    launch lock, `provision` does not. Exit 3: created or deleted, entries not
    updated; the instance is not undone, and `katmate-vm menu` recovers.
    `delete --purge` asks for the instance name on a terminal only (a
    non-terminal stdin is refused) and discards typeahead before each prompt;
    an empty answer re-asks, up to three prompts, and a mismatch refuses at
    once. A refusal removes nothing (cu5f). On MINIS a session cannot answer
    the prompt: the operator runs `delete --purge` himself over `ssh -t`
    (cu7). `--home-size` is the new home
    LV's size: default 10G, a whole number of GiB, refused above the thin
    pool's size and with `--reuse-home`, held by the LV and not by T1;
    `provision` always makes 10G (hs1).
    `build <layer>` (cu6) builds a layer from its manifest: it runs
    `katmate-builder-prepare --check`, starts `katmate-builder@<layer>`,
    blocks, and exits 0 only when the layer is frozen and its meta written; on
    an interrupt it exits 1 and leaves the build running. There is no
    `create --from`: a user layer is `build`, then `create --layer`.
    Journal: `journalctl -t katmate-vm`.
  - **The layer builder (cu6, `e5bd14f`; ADR-043's note of 2026-11-28).**
    `katmate-builder@.service` (T3), the instance name being the layer; T4
    helpers `/usr/lib/katmate/katmate-builder-prepare` (`ExecStartPre=+`;
    `--check <layer>` runs the refusals alone and writes nothing) and
    `katmate-builder-finish` (`ExecStopPost=+`); the guest program
    `/usr/lib/katmate/layer-builder/guest.sh` on a read-only disk (moved from
    `build/`; `build/app-layer-vm.sh` is removed). The data disk is VERSION 2
    (members `VERSION`, `manifest`); the builder writes
    `/etc/katmate/run-whitelist` into the layer. Build logs:
    `/var/log/katmate/builder/<layer>/<UTC stamp>/`, directories 0700, files
    0600. Measured on MINIS: a web-set build 62–84 s, a two-package build
    25 s. MINIS has `/etc/katmate/layer/` (empty, `root:root 0755`) and
    `/var/log/katmate/builder/` (empty, root 0700) since cu6; the test
    artefacts were removed. Recovery of a held slot 06: *Slot 06 recovery*
    below.
  - **The builder's network phases (rel4).** `guest.sh` runs `net-wait`
    before every attempt at the network: it passes only on a real `InRelease`
    of each source (Debian's origin and codename, a clearsigned file), so a
    captive portal's page does not count; apt's own signature check is
    unchanged. Then `apt-update`, `apt-resolve` (a simulated install, so that
    a package that does not exist is not taken for a network failure),
    `apt-download` and `apt-install` without the network. Output goes through
    a pipe; `KMB-RX <bytes>` reports progress every 30 s, and `KMB-TRY` after
    each attempt what apt keeps (`kept=`, `new=`, in bytes) and the attempts
    in a row that brought nothing (`idle=`).
    `katmate-builder-watch@<layer>.service` (T3, bound to the builder's unit)
    runs the T4 helper `/usr/lib/katmate/katmate-builder-watch`, which reads
    the console in the journal and stops a build that no longer moves; the
    result is then `FAIL` with *stopped by katmate-builder-watch*. Limits:
    [`docs/PARAMETERS.md`](PARAMETERS.md), *The default-layer unit*.
  - **Layers since cu7:** the release's layers are T3 manifests at
    `/usr/lib/katmate/layer/<layer>.toml`, built at boot by
    `katmate-default-layers.service` (each one without a meta) or by hand with
    `katmate-vm build <layer>`. A release carries no layer image.
  - **The default-layers unit (cu7, `166f563`; ADR-043's note of
    2026-11-29).** `katmate-default-layers.service` (T3, oneshot, ordered
    after `katmate-sys-driver@netvm.service` and never pulling it in) runs
    the T4 helper `/usr/lib/katmate/katmate-default-layers`; status in
    `/run/katmate/default-layers/status`; the desktop's notifier is
    `km-default-layers-notify` (`desktop/README.md`). Parameters:
    [`docs/PARAMETERS.md`](PARAMETERS.md), *The default-layer unit*. Test
    record, MINIS, 2026-11-29 (reports outside the repository):
    - **T1, nothing to build:** exit 0, `STATE=nothing`, no builder started,
      nothing outside the status changed.
    - **T2, the web set** (test layer `cu7w`): built in 76 s, provisioned,
      menu entries written; its AppVM launched and ran `foot`. Pool growth
      931.84 MiB, of which the home 75.78 MiB: 856 MiB for the layer and the
      delta. `LAYER_RESERVE_MB=3072` in `installer/install.sh` is three times
      that, rounded up to a GiB. Two-package layers built in 22–30 s each,
      about 247 MiB of pool growth each.
    - **T3, offline** (uplink cable out): apt printed `Temporary failure
      resolving` and `W: Some index files failed to download` and exited 0;
      the `*_Packages` check in `guest.sh` turned that into `KMB-RESULT FAIL
      apt-update 1` after 13 s. The second layer was not tried; the unit
      failed (`Result=exit-code`); slot 06 was released and the snapshot
      removed, only the log directory stayed. With the cable back both layers
      built at the next start. The generator's skip ran live: the menu run
      after the first layer logged one skip line for the instance whose layer
      was still to come.
    - **T4, a real boot** (one test layer unbuilt): netVM started by its own
      enablement at 29.37 s, the oneshot after it; `multi-user.target` and
      `graphical.target` were reached at 29.56 s, 37.7 s before the oneshot
      ended, so greetd and the login were not delayed; the builder ran inside
      the oneshot's window. The readiness poll took 6.1 s from netVM
      `active` to PING answered and the slot 06 socket present.
      `systemd-analyze` counted the oneshot into userspace time: 39.9 s,
      against 2.2 s to `graphical.target`.
    - **Notifications:** the path unit fired on the status rename; at login
      the state was shown once; at a re-login the sway line started the
      notifier, which stayed silent for a run already shown. With linger on
      (above); an installed host's login path is inferred until B1.
    - **Cleanup:** every test artefact removed; LVs, state directories, pool
      percentages, `cid next` and slots back to the baseline.
      `~/katmate-dev/cu7/` (scripts, outputs, `prev/`) is on the Acer since
      2027-01-01: `~/Claude.assistent/rel4/minis-old/cu7/`.
  - **Layer rebuild and delta renewal (l71, `d058391`; ADR-045).** Test
    record, MINIS, 2026-11-30, on the two-package test layer `l71t` (reports
    outside the repository):
    - **R1, rebuild and renew: PASS.** `--rebuild` built B and kept A; the
      instance was refused at start with the renew message; after `renew` a
      start ran a listed binary; a second `--rebuild` removed the unbacked A
      and built into it.
    - **R2, a failed rebuild: PASS.** Uplink cable out: the rebuild failed in
      `apt-update` after 13 s; the meta, the LV list and the delta were
      byte-identical, and the instance started.
    - **R3, renew's limits: PASS.** Refused while the instance ran and while a
      QEMU held the delta; T1's sha256 and the home (mounted `ro,noload`, a
      marker file included) unchanged by renew; a home without a delta was
      renewed.
    - **R5, a backed generation: PASS.** With a delta still backing the other
      generation, `--rebuild` was refused and named the instance.
    - **R4** (B4 across a foundation change) is open; it is taken in the
      release run, step 2 item 4.
    - **Numbers:** a first build in 20 s, rebuilds in 20 s and 21 s, the
      offline rebuild failed in 13 s; one generation about 215 MiB of pool
      (0.03 % of 700 GiB), two coexisting at that extra cost; a fresh delta
      196768 B, about 1.5 MiB written by one boot. The five release
      instances started through the backing check unchanged.
    - `~/katmate-dev/l71/` is on the Acer since 2027-01-01:
      `~/Claude.assistent/rel4/minis-old/l71/`.
  - **`katmate-alloc slot hold|unhold <netvm> <slot> <holder> <link_id>`**
    (cu6), for reserved slots only; `claim`, `find` and `release` refuse a
    match on a reserved slot, and `katmate-generate-env` refuses an instance
    named by a reserved slot's owner.
  - **`/usr/lib/katmate/katmate-t1-read`** `root:root 0755` (cu4, in the
    tree): `<instance>` → `key=value` through `km_t1_read`; `--pairs`.
  - **`/usr/lib/katmate/katmate-generate-menu`** `root:root 0755` (cu5, in
    the tree; was `installer/gen-desktop-entries`): `<t1-vm-dir> <t2-dir>
    <outdir>`, run by `katmate-vm menu` and once by the installer.
  - **The tree's installed set** is every file under `host/usr` (`cp -a`,
    `installer/install.sh`; `git ls-files host/usr` lists them, 24 since rel4)
    and
    `ping-client`, `katmate-alloc`, `katmate-vm` (against that build output).
  - **`/etc/sudoers.d/katmate-launch`** `root:root 0440`, `ebfb91fe…`, staged
    in the Acer's ignored `local/etc/sudoers.d/` (HOST-CONFIG § 13).
    SECURITY-MODEL gap 17. Sufficiency **UNVERIFIED** while `katmate-dev`
    exists (R158).
  - **The launcher:** `km-menu` (fuzzel) on `$mod+space`; the power menu on
    the bar's `custom/arch`. Deployed at the system paths of
    `desktop/README.md` § *Deployment* (HOST-CONFIG § 14). Reload sway with
    `swaymsg reload`, waybar with SIGUSR2. The desktop entries are state in
    `/var/lib/katmate/desktop/applications/`; `katmate-vm create` and
    `delete` rewrite them, and after a layer rebuild or a hand-edited T1
    `sudo /usr/lib/katmate/katmate-vm menu` does.
  - **Locks and owners:** `/run/katmate/launch/` (`root:root 0700`, `flock`)
    serialises the launcher; slot owners, `alloc.lock` and `link-id` are in
    `/run/katmate/link/<netvm>/`, written and removed by `katmate-alloc`.

- **Disk chain**: three-level LVM-thin chain proven live through a full
  boot/render/shutdown cycle.

## Deploying host files by hand

The form used for a change to `/usr/lib/katmate/` or a unit on MINIS between
installs (cu6). Every ssh script runs with `-o ConnectTimeout=10`.

1. Sync with the rsync form of record (*Dev access to MINIS*), dry run
   (`-an --itemize-changes`) first.
2. For a Rust change, `cargo build --release` on MINIS, then `strings <bin> |
   grep` for a string new in the change: rsync preserves mtime, so cargo may
   skip the rebuild and the old binary is what gets installed.
3. Copy the installed versions to `~/katmate-dev/<session>/prev/` first.
4. Install with `sudo -n install -o root -g root -m <mode>`.
5. Read back the sha256 of every installed file against the tree (or the
   build output).
6. `sudo -n systemctl daemon-reload` when a unit changed.

## Slot 06 recovery

For a build that leaves slot 06 held (`katmate-builder-finish` releases only
what its own invocation recorded):

```
sudo /usr/lib/katmate/katmate-alloc slot list netvm
sudo systemctl is-active katmate-builder@LAYER.service    # must not be active
sudo /usr/lib/katmate/ping-client netcfg-remove 3 206     # only if a REMOVE failed
sudo rm -f /run/katmate/link/netvm/06/appvm               # a stale node; finish never removes one it did not bind
sudo /usr/lib/katmate/katmate-alloc slot unhold netvm 06 builder_LAYER 206
```

## Release run

Written for `v0.2.0-beta` (rel1, 2026-10-23) and corrected by its run (rel2,
rel3, 2026-10-23 to 2026-10-30); for another tag, replace the tag throughout.
`<tag>` and `<notes-file>` are placeholders, to be filled in before running the
command.
The release set and its signing: [ADR-020](adr/ADR-020.md) and
[ADR-042](adr/ADR-042.md), revision notes of 2026-10-23.
`tools/make-release.sh` prints step 3 itself, for the paths of its run. The
MINIS address is the one under *Dev access to MINIS* above (volatile); the
script's `BUILD_HOST_SSH` changes with it. Every reboot below needs the
operator at MINIS (LUKS passphrase, then the network, the tunnel and sshd by
hand).

**1. Acer: tag, archive, copy.** From a clean tree at `main`; the rsync dry
run (`-an --itemize-changes`) first. The tag is pushed only at publish.

```
cd ~/katmate-os
git fetch origin && git status --short && git rev-parse HEAD origin/main
git tag -s -u 3F49AE514562ACD3FF9D6049F8841B7B3D3AB436 -m "KatMate OS v0.2.0-beta" v0.2.0-beta
git tag -v v0.2.0-beta
mkdir -p ~/release-v0.2.0-beta
git -c tar.umask=0022 archive --format=tar.gz --prefix=katmate-os-v0.2.0-beta/ -o ~/release-v0.2.0-beta/katmate-os-v0.2.0-beta.tar.gz v0.2.0-beta
rsync -a --delete --exclude=.git/ --exclude=trixie-build/ --exclude=out/ --exclude=agent/target/ --exclude=git-cli.txt ~/katmate-os/ host@10.3.1.171:/home/host/katmate-build/
ssh host@10.3.1.171 mkdir -p /home/host/release-v0.2.0-beta/in
scp ~/release-v0.2.0-beta/katmate-os-v0.2.0-beta.tar.gz host@10.3.1.171:/home/host/release-v0.2.0-beta/in/
```

**2. MINIS: medium, images, release set.** In this order:

1. **The medium.** It needs only the archive and the host's own network, and
   it is the step the keyring deadline binds
   ([open problem #66](OPEN-PROBLEMS.md)). `iso.sh` retries the offline
   repository's download three times; a run that still fails on a download is
   re-run in the same form after its `--out` is moved aside.
2. **The `--built-after` stamp.**
3. **The host binaries, clean:** in `agent/`, `cargo clean`, then
   `cargo build --release --locked`; `vm-agent` and `netvm-agent` into
   `out/`; `ping-client`, `katmate-alloc`, `katmate-vm` into
   `/usr/lib/katmate/` (`root:root 0755`).
4. **The foundation and the layers** (rewritten 2026-11-30 for
   [ADR-045](adr/ADR-045.md); operator's ruling). The foundation only: the
   stuck-`jbd2` test (`docs/INVARIANTS.md`), `lvchange -an` and `lvremove`
   without `-f`, then `make foundation`. It and `build/netvm.sh` need the
   host's `debian-archive-keyring` and stop without it; the log must show
   *"Valid Release signature"*. The layers and the instance deltas
   stay, and no layer is built on the host: since cu7 the release set is the
   foundation and netVM only (`IMAGES=(foundation netvm)`, no layer metas,
   no gate mode). The layers are thin snapshots, so removing the foundation
   LV leaves them intact; that is what lets them stand as generation A until
   `--rebuild`. MINIS's release-built layers (`web`, `office`, `vault`) have
   a meta naming generation A. Then ADR-045's gate R4: start one instance
   and see B4's stale refusal; `sudo katmate-vm build --rebuild <layer>` for
   each of the three layers; `sudo katmate-vm renew <name>` for the five
   instances; start one instance.
5. **netVM, with two reboots.** `systemctl disable katmate-sys-driver@netvm`
   → reboot → stuck-`jbd2` test → `lvchange -an` and `lvremove
   vg0/vm_sys_netvm` (no `-f`) → `build/netvm.sh` without
   `KATMATE_DEV_ROOT_HASH` → **reboot** (the build leaves the `jbd2` hold, and
   `make-release.sh` refuses an open LV) → stuck-`jbd2` test →
   `make-release.sh` → `systemctl enable --now katmate-sys-driver@netvm`.
   netVM is never booted between its build and `make-release.sh`.
   After each reboot `sysctl kernel.io_uring_disabled` reads `2`, and the
   enable at the end logs the check's *"io_uring disabled for every process"*
   line in netVM's start ([HOST-CONFIG](HOST-CONFIG.md) § 17).
6. **[2026-11-30: replaced by item 4 since [ADR-045](adr/ADR-045.md); the
   rest is left as written.]** **The instance deltas again** (rel2's form, before cu7), over the new layers, in `katmate-vm`'s
   form: per instance `katmate-check-image --layer <layer>` for the LV,
   `katmate-activate-lvs --layer <layer>`, `qemu-img create -q -f qcow2 -F raw
   -b /dev/vg0/<layer LV> <delta> 10G`, mode `0644`; then `katmate-vm menu`.
   T1 files and homes are kept ([open problem #71](OPEN-PROBLEMS.md)).

Before every step that fetches from the network (1, 4, `build/netvm.sh`),
`ip -6 rule list` must show `100: from all unreachable`; no script checks it.

```
sudo /home/host/katmate-build/build/iso.sh --archive /home/host/release-v0.2.0-beta/in/katmate-os-v0.2.0-beta.tar.gz --out /home/host/release-v0.2.0-beta/iso
date -u +%Y-%m-%dT%H:%M:%SZ > /home/host/release-v0.2.0-beta/built-after
```

After the image builds and the second reboot:

```
sudo /home/host/katmate-build/tools/make-release.sh --tag v0.2.0-beta --archive /home/host/release-v0.2.0-beta/in/katmate-os-v0.2.0-beta.tar.gz --iso /home/host/release-v0.2.0-beta/iso/katmate-install-v0.2.0-beta-x86_64.iso --out /home/host/release-v0.2.0-beta/out --built-after (cat /home/host/release-v0.2.0-beta/built-after)
sudo systemctl enable --now katmate-sys-driver@netvm
```

**3. Acer: check, sign, verify, copy the signature back.** One chain:
nothing is signed after a failed step.

```
cd ~/katmate-os && git tag -v v0.2.0-beta \
  && scp host@10.3.1.171:/home/host/release-v0.2.0-beta/out/SHA256SUMS ~/release-v0.2.0-beta/SHA256SUMS \
  && cd ~/release-v0.2.0-beta && sha256sum -c --ignore-missing SHA256SUMS \
  && gpg --local-user 3F49AE514562ACD3FF9D6049F8841B7B3D3AB436 --armor --detach-sign --output SHA256SUMS.asc SHA256SUMS \
  && gpg --verify SHA256SUMS.asc SHA256SUMS
scp ~/release-v0.2.0-beta/SHA256SUMS.asc host@10.3.1.171:/home/host/release-v0.2.0-beta/
```

Expected: `katmate-os-v0.2.0-beta.tar.gz: OK`, then a good signature from
KatMate. The signature goes back to MINIS for the install media.

**4. MINIS: the media for the Cubi gate**, as in
[`docs/INSTALL.md`](INSTALL.md): the ISO on one stick, every file of `out/`
except the ISO plus `SHA256SUMS.asc` on a `KMRELEASE` disk, each checked
after the write. The gate installs from them before anything is published.
**Since cu7 the gate is ADR-043's B1** (operator's ruling, 2026-11-29; path
P1, after open problem #66 clears): the Cubi's first boot builds `web`,
`office` and `vault`. Record the pool's `Data%` before and after each layer;
`LAYER_RESERVE_MB` (`installer/install.sh`) is corrected before publishing
if `office` exceeds it. B1 also checks that the desktop user is not in `disk`
(`id -nG`) and records `efibootmgr -v` (open problem #79).

**5. Publish, after the Cubi gate passes** (Acer; `gh` logged in as KatMate).
The upload took about two hours on the lab's LTE uplink.

```
rsync -a --partial --progress host@10.3.1.171:/home/host/release-v0.2.0-beta/out/ ~/release-v0.2.0-beta/out/
cd ~/release-v0.2.0-beta/out && cmp SHA256SUMS ../SHA256SUMS && sha256sum -c SHA256SUMS && cp ../SHA256SUMS.asc . && gpg --verify SHA256SUMS.asc SHA256SUMS
cd ~/katmate-os && git push origin v0.2.0-beta
gh release create <tag> --repo KatMate/katmate-os --verify-tag --draft --prerelease --title "KatMate OS <tag>" --notes-file <notes-file> ~/release-<tag>/out/*
```

Then compare each asset's `digest` with `SHA256SUMS` before publishing:

```
gh api repos/KatMate/katmate-os/releases --jq '.[] | select(.tag_name=="<tag>") | "draft=\(.draft) assets=\(.assets|length)", (.assets[] | "\(.digest) \(.size) \(.name) \(.state)")'
gh api -X PATCH repos/KatMate/katmate-os/releases/(gh api repos/KatMate/katmate-os/releases --jq '.[] | select(.tag_name=="<tag>") | .id') -F draft=false
```

`gh release edit --draft=false` returned HTTP 500 for `v0.2.0-beta`; the
minimal `PATCH` published it. Only the current release is kept: the previous
one goes with `gh release delete` (for the beta: `v0.2.0-alpha2 --yes`), and
its tag stays.
