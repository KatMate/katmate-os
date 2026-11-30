//! Fixtures: a temp tree with the alpha's T1 templates, the real
//! `katmate-lib.sh` and `katmate-t1-read` with their path constants rewritten
//! into it (the method of host/tests/test-layer-run.sh), the real
//! `katmate-generate-menu` beside them with three layer metas, a stub
//! `systemctl`, and a recording [`Fake`] host for LVM, mkfs, mount and qemu-img.

use crate::build;
use crate::host::{reason, Host, RealHost};
use crate::t1::{self, Props};
use crate::vm::{self, CreateOpts, Env};
use katmate_alloc::{write_file, Owner};
use std::cell::RefCell;
use std::collections::{BTreeSet, VecDeque};
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..")
}

/// Literal replacement that must match, as `rw` in test-layer-run.sh.
fn rw(text: &str, from: &str, to: &str) -> String {
    assert!(text.contains(from), "rewrite target absent: {from}");
    text.replace(from, to)
}

fn exe(path: &Path, text: &str) {
    let tmp = path.with_extension("new");
    fs::write(&tmp, text).unwrap();
    fs::set_permissions(&tmp, fs::Permissions::from_mode(0o755)).unwrap();
    fs::rename(&tmp, path).unwrap();
}

struct Fixture {
    root: PathBuf,
    env: Env,
}

impl Fixture {
    fn new() -> Fixture {
        static SEQ: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!("katmate-vm-test.{}.{}", std::process::id(), SEQ.fetch_add(1, Ordering::Relaxed)));
        for d in ["etc/katmate/vm", "var/lib/katmate/instances", "run/katmate", "lib", "bin", "units"] {
            fs::create_dir_all(root.join(d)).unwrap();
        }
        let k = repo().join("host/usr/lib/katmate");
        let lib = fs::read_to_string(k.join("katmate-lib.sh")).unwrap();
        let lib = rw(&lib, "KM_ETC_VM=\"/etc/katmate/vm\"", &format!("KM_ETC_VM=\"{}\"", root.join("etc/katmate/vm").display()));
        fs::write(root.join("lib/katmate-lib.sh"), lib).unwrap();
        let reader = fs::read_to_string(k.join("katmate-t1-read")).unwrap();
        let reader = rw(&reader, "source /usr/lib/katmate/katmate-lib.sh", &format!("source {}", root.join("lib/katmate-lib.sh").display()));
        exe(&root.join("lib/katmate-t1-read"), &reader);
        let gen = fs::read_to_string(k.join("katmate-generate-menu")).unwrap();
        let gen = rw(&gen, "LOGGER=/usr/bin/logger", &format!("LOGGER={}", root.join("bin/logger").display()));
        exe(&root.join("lib/katmate-generate-menu"), &gen);
        // The generator's own journal lines (cu7 ruling 6), one per line.
        exe(&root.join("bin/logger"), &format!("#!/bin/sh\nprintf '%s\\n' \"$*\" >>'{}'\n", root.join("generator-journal").display()));
        for (layer, run) in [("web", "firefox-esr foot pcmanfm"), ("office", "libreoffice foot pcmanfm"), ("vault", "keepassxc foot pcmanfm")] {
            fs::write(root.join(format!("var/lib/katmate/app-{layer}.meta")), format!("KATMATE_META_VERSION=1\nRUN={run}\n")).unwrap();
        }
        exe(
            &root.join("bin/systemctl"),
            &format!("#!/bin/sh\nf='{}'/\"$2\"\nif [ -f \"$f\" ]; then cat \"$f\"; else echo inactive; fi\nexit 3\n", root.join("units").display()),
        );
        for f in fs::read_dir(repo().join("installer/t1")).unwrap() {
            let f = f.unwrap().path();
            let stem = f.file_name().unwrap().to_string_lossy().trim_end_matches(".toml.in").to_string();
            fs::copy(&f, root.join("etc/katmate/vm").join(format!("{stem}.toml"))).unwrap();
        }
        let env = Env {
            etc_vm: root.join("etc/katmate/vm"),
            instances: root.join("var/lib/katmate/instances"),
            run_dir: root.join("run/katmate"),
            t2: root.join("var/lib/katmate"),
            desktop: root.join("var/lib/katmate/desktop"),
            bin: root.join("bin"),
            lib: root.join("lib"),
            lock_timeout: Duration::from_millis(300),
            builder_log: root.join("log/builder"),
            poll: Duration::from_millis(5),
            interrupted: Box::leak(Box::new(std::sync::atomic::AtomicBool::new(false))),
        };
        Fixture { root, env }
    }

    fn unit(&self, unit: &str, state: &str) {
        fs::write(self.root.join("units").join(unit), format!("{state}\n")).unwrap();
    }

    /// The installer's five AppVMs with their deltas: the generator writes
    /// entries for a provisioned instance only (cu7 ruling 6).
    fn provisioned(&self) {
        for i in ["app_personal", "app_sandbox", "app_vault", "app_web", "app_work"] {
            fs::write(self.env.delta_path(i), b"").unwrap();
        }
    }

    fn generator_journal(&self) -> Vec<String> {
        fs::read_to_string(self.root.join("generator-journal")).map(|t| t.lines().map(String::from).collect()).unwrap_or_default()
    }

    fn owner(&self, netvm: &str, slot: &str, instance: &str, link_id: u32) {
        let d = self.env.run_dir.join("link").join(netvm);
        for s in katmate_alloc::SLOTS {
            fs::create_dir_all(d.join(s)).unwrap();
        }
        write_file(&d.join(slot).join("owner"), &Owner { instance: instance.into(), link_id }.text(), true).unwrap();
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

/// Runs the helpers for real; records and answers everything else. `lvs`
/// holds the LV set as `vg/lv`.
struct Fake {
    calls: RefCell<Vec<String>>,
    lvs: RefCell<BTreeSet<String>>,
    fail_on: Option<String>,
    check_image: Result<String, String>,
    blkid: String,
    tty: bool,
    /// One per prompt, in order; a prompt beyond them is a test failure.
    answers: RefCell<VecDeque<String>>,
    /// The errno `flush_input` fails with.
    flush_errno: Option<i32>,
    /// Rewrites one instance read's output: what a parser disagreeing with
    /// the writer would answer.
    tamper: Option<(&'static str, &'static str)>,
    /// Raises SIGHUP at the call starting with this, and records how many
    /// SIGHUPs had been handled right after the raise.
    hup_at: Option<&'static str>,
    hups_seen_at_raise: RefCell<Option<usize>>,
    /// What `lvs -o lv_size` answers for the pool.
    pool_size: String,
    /// `katmate-builder-prepare --check`, `systemctl start` and the unit's
    /// `InvocationID` (build).
    prepare_check: Result<String, String>,
    start: Result<String, String>,
    invocation: String,
    /// `qemu-img info` of a delta, and `lvs -o lv_attr`.
    info: Result<String, String>,
    lv_attr: String,
}

static HUPS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

extern "C" fn on_hup(_: libc::c_int) {
    HUPS.fetch_add(1, Ordering::SeqCst);
}

impl Fake {
    fn new() -> Fake {
        Fake {
            calls: RefCell::new(Vec::new()),
            lvs: RefCell::new(["vg0/vm_tpl_foundation", "vg0/vm_app_web", "vg0/vm_app_web_home"].map(String::from).into()),
            fail_on: None,
            check_image: Ok("[katmate-check-image] layer 'web' OK\nAPP_LV=vg0/vm_app_web\n".into()),
            blkid: "ext4\n".into(),
            tty: true,
            answers: RefCell::new(VecDeque::new()),
            flush_errno: None,
            tamper: None,
            hup_at: None,
            hups_seen_at_raise: RefCell::new(None),
            // MINIS's vm_pool, 700 GiB (hs1 A.2).
            pool_size: "  751619276800\n".into(),
            prepare_check: Ok("[katmate-builder-prepare] layer 'cu6a': may be built\n".into()),
            start: Ok(String::new()),
            invocation: "0123456789abcdef0123456789abcdef".into(),
            info: Ok(backing("/dev/vg0/vm_app_web")),
            lv_attr: "  Vwi-a-tz--\n".into(),
        }
    }

    fn calls(&self) -> Vec<String> {
        self.calls.borrow().clone()
    }

    fn called(&self, prefix: &str) -> bool {
        self.calls.borrow().iter().any(|c| c.starts_with(prefix))
    }
}

impl Host for Fake {
    fn run(&self, argv: &[&str]) -> Result<String, String> {
        let prog = Path::new(argv[0]).file_name().unwrap().to_string_lossy().into_owned();
        let line = std::iter::once(prog.as_str()).chain(argv[1..].iter().copied()).collect::<Vec<_>>().join(" ");
        self.calls.borrow_mut().push(line.clone());
        if self.hup_at.is_some_and(|h| line.starts_with(h)) {
            // raise(3) targets this thread, whose mask SignalBlock sets.
            unsafe { libc::raise(libc::SIGHUP) };
            *self.hups_seen_at_raise.borrow_mut() = Some(HUPS.load(Ordering::SeqCst));
        }
        if self.fail_on.as_deref().is_some_and(|f| line.starts_with(f)) {
            return Err(format!("{line}: injected failure"));
        }
        match prog.as_str() {
            "katmate-t1-read" => match (self.tamper, argv[1]) {
                (Some((from, to)), a) if a != "--pairs" => RealHost.run(argv).map(|o| o.replace(from, to)),
                _ => RealHost.run(argv),
            },
            "katmate-check-image" => self.check_image.clone(),
            "katmate-builder-prepare" => self.prepare_check.clone(),
            "systemctl" if argv[1] == "start" => self.start.clone(),
            "systemctl" if argv[1] == "show" => Ok(format!("{}\n", self.invocation)),
            "katmate-generate-menu" => RealHost.run(argv),
            "lvs" if argv.contains(&"vg_name,lv_name") => Ok(self.lvs.borrow().iter().map(|l| format!("  {l}\n")).collect()),
            "lvs" if argv.contains(&"lv_size") => Ok(self.pool_size.clone()),
            "lvs" => Ok(self.lv_attr.clone()),
            "lvcreate" => {
                let vg = argv[argv.iter().position(|a| *a == "-T").unwrap() + 1].split('/').next().unwrap();
                let lv = argv[argv.iter().position(|a| *a == "-n").unwrap() + 1];
                self.lvs.borrow_mut().insert(format!("{vg}/{lv}"));
                Ok(String::new())
            }
            "lvremove" => {
                assert!(self.lvs.borrow_mut().remove(*argv.last().unwrap()), "lvremove of an absent LV");
                Ok(String::new())
            }
            "stat" => Ok("1000:1000 700\n".into()),
            "blkid" => Ok(self.blkid.clone()),
            "qemu-img" if argv[1] == "info" => self.info.clone(),
            "qemu-img" => {
                assert_eq!(argv[1], "create");
                fs::write(argv[argv.len() - 2], b"QFI\xfb").unwrap();
                Ok(String::new())
            }
            _ => Ok(String::new()),
        }
    }

    fn stdin_is_tty(&self) -> bool {
        self.tty
    }

    fn flush_input(&self) -> std::io::Result<()> {
        self.calls.borrow_mut().push("flush".into());
        self.flush_errno.map_or(Ok(()), |e| Err(std::io::Error::from_raw_os_error(e)))
    }

    fn ask(&self, prompt: &str) -> Result<String, String> {
        self.calls.borrow_mut().push(format!("ask {prompt}"));
        Ok(self.answers.borrow_mut().pop_front().unwrap_or_else(|| panic!("a prompt with no answer scripted: {prompt}")))
    }
}

/// `qemu-img info`'s answer for a delta over `dev`, in its human form.
fn backing(dev: &str) -> String {
    format!("image: delta\nfile format: qcow2\nvirtual size: 10 GiB (10737418240 bytes)\nbacking file: {dev}\nbacking file format: raw\n")
}

fn answers(a: &[&str]) -> RefCell<VecDeque<String>> {
    RefCell::new(a.iter().map(|s| s.to_string()).collect())
}

fn opts(name: &str) -> CreateOpts {
    CreateOpts {
        name: name.into(),
        layer: "web".into(),
        mem: t1::MEM_DEFAULT.into(),
        vcpus: t1::VCPUS_DEFAULT.into(),
        home_size: vm::HOME_LV_SIZE.into(),
        offline: false,
        reuse_home: false,
    }
}

fn mode(p: &Path) -> u32 {
    fs::metadata(p).unwrap().permissions().mode() & 0o7777
}

// --- T1 text ------------------------------------------------------------------

#[test]
fn t1_text_is_the_template_key_set() {
    let p = Props { cid: 32, manifest: "web".into(), netvm: "netvm".into(), mem: "2G".into(), vcpus: "2".into() };
    assert_eq!(
        t1::text("app_x", &p),
        "# T1 instance properties of app_x, written by katmate-vm create (ADR-032 §1).\n\
         class = \"app\"\ncid = 32\nmanifest = \"web\"\nnetvm = \"netvm\"\npersistence = \"persistent\"\n\
         identity = false\ndisposable = false\nmem = \"2G\"\nvcpus = 2\n"
    );
    // The same nine keys as installer/t1/app_sandbox.toml.in, the template it follows.
    let tpl = fs::read_to_string(repo().join("installer/t1/app_sandbox.toml.in")).unwrap();
    let keys = |s: &str| -> Vec<String> { s.lines().filter(|l| !l.starts_with('#') && l.contains('=')).map(|l| l.split('=').next().unwrap().trim().to_string()).collect() };
    assert_eq!(keys(&t1::text("app_x", &p)), keys(&tpl));
    assert_eq!(t1::expected(&p).len(), 9);
}

#[test]
fn mem_and_vcpus_patterns() {
    for ok in ["2G", "512M", "16G"] {
        assert!(t1::check_mem(ok).is_ok(), "{ok}");
    }
    for bad in ["", "G", "2", "2g", "2GB", "-2G", "2 G"] {
        assert!(t1::check_mem(bad).is_err(), "{bad}");
    }
    for ok in ["1", "2", "16"] {
        assert!(t1::check_vcpus(ok).is_ok(), "{ok}");
    }
    for bad in ["", "0", "02", "-1", "2x"] {
        assert!(t1::check_vcpus(bad).is_err(), "{bad}");
    }
}

#[test]
fn kv_parse_and_diff() {
    let m = t1::parse_kv("a=1\nb=x=y\nc=\n").unwrap();
    assert_eq!(m.get("b").unwrap(), "x=y");
    assert_eq!(m.get("c").unwrap(), "");
    assert!(t1::parse_kv("a=1\na=2\n").is_err());
    assert!(t1::parse_kv("novalue\n").is_err());
    let w = t1::parse_kv("a=1\nb=2\n").unwrap();
    let g = t1::parse_kv("a=1\nb=3\nc=4\n").unwrap();
    assert_eq!(t1::diff(&w, &g), vec!["b: wrote '2', read '3'", "c: not written, read '4'"]);
}

#[test]
fn app_lv_line() {
    assert_eq!(vm::parse_app_lv("x\nAPP_LV=vg0/vm_app_web\n").unwrap(), ("vg0".into(), "vm_app_web".into()));
    for bad in ["", "APP_LV=\n", "APP_LV=vm_app_web\n", "APP_LV=vg0/\n", "APP_LV=vg0/a b\n", "APP_LV=-x/y\n", "APP_LV=vg0/x\nmore\n"] {
        assert!(vm::parse_app_lv(bad).is_err(), "{bad:?}");
    }
}

#[test]
fn names() {
    assert!(vm::check_app_name("app_cu4a").is_ok());
    for bad in ["cu4a", "app_", "netvm", "gw_w2", "App_x", "app-x", "../app_x", ""] {
        assert!(vm::check_app_name(bad).is_err(), "{bad}");
    }
    assert!(vm::check_app_name("cu4a").unwrap_err().contains("does not begin with app_"));
}

#[test]
fn failure_reason_prefers_fatal_lines() {
    assert_eq!(reason("log\n", "[x] FATAL: one\nnoise\n[x] FATAL: two\n"), "[x] FATAL: one | [x] FATAL: two");
    assert_eq!(reason("out\n", "a\nlast\n\n"), "last");
    assert_eq!(reason("first\nlast out\n", ""), "last out");
}

// --- create -------------------------------------------------------------------

#[test]
fn create_writes_t1_home_and_delta_in_order() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_cu4a")).unwrap();

    let t1p = f.env.t1_path("app_cu4a");
    let want = Props { cid: 32, manifest: "web".into(), netvm: "netvm".into(), mem: "2G".into(), vcpus: "2".into() };
    assert_eq!(fs::read_to_string(&t1p).unwrap(), t1::text("app_cu4a", &want));
    assert_eq!(mode(&t1p), 0o644);
    let delta = f.env.delta_path("app_cu4a");
    assert_eq!(mode(&delta), 0o644);
    assert!(h.lvs.borrow().contains("vg0/vm_app_cu4a_home"));

    let calls = h.calls();
    let order: Vec<&str> = calls
        .iter()
        .map(|c| c.split(' ').next().unwrap())
        .filter(|p| !matches!(*p, "lvs" | "logger"))
        .collect();
    assert_eq!(
        order,
        [
            "katmate-check-image", "katmate-activate-lvs", "katmate-t1-read", "katmate-t1-read", "lvcreate", "udevadm", "mkfs.ext4",
            "mount", "install", "stat", "umount", "qemu-img", "katmate-generate-menu"
        ]
    );
    // The menu is rewritten under the lock, before the outcome line.
    let pos = |p: &str| calls.iter().position(|c| c.starts_with(p)).unwrap();
    assert!(pos("qemu-img") < pos("katmate-generate-menu") && pos("katmate-generate-menu") < pos("logger"));
    assert!(h.called("lvcreate -q -V 10G -T vg0/vm_pool -n vm_app_cu4a_home"));
    assert!(h.called("katmate-t1-read app_cu4a"));
    assert!(h.called(&format!("qemu-img create -q -f qcow2 -F raw -b /dev/vg0/vm_app_web {} 10G", delta.display())));
    assert!(h.called(&format!("install -d -o 1000 -g 1000 -m 0700 {}/user", f.env.run_dir.join("katmate-vm/app_cu4a").display())));
    // The mount point is gone, its parent is root-only.
    assert!(!f.env.run_dir.join("katmate-vm/app_cu4a").exists());
    assert_eq!(mode(&f.env.run_dir.join("katmate-vm")), 0o700);
    assert_eq!(mode(&f.env.run_dir.join("launch")), 0o700);
}

#[test]
fn create_offline_and_options_read_back() {
    let f = Fixture::new();
    let h = Fake::new();
    let mut o = opts("app_off");
    o.offline = true;
    o.mem = "512M".into();
    o.vcpus = "1".into();
    vm::create(&f.env, &h, &o).unwrap();
    let out = RealHost.run(&[f.env.lib.join("katmate-t1-read").to_str().unwrap(), "app_off"]).unwrap();
    assert_eq!(out, "cid=32\nclass=app\ndisposable=false\nidentity=false\nmanifest=web\nmem=512M\nnetvm=\npersistence=persistent\nvcpus=1\n");
}

#[test]
fn cid_is_the_lowest_free_over_the_tree() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_a")).unwrap();
    vm::create(&f.env, &h, &opts("app_b")).unwrap();
    fs::remove_file(f.env.t1_path("app_a")).unwrap();
    fs::remove_file(f.env.delta_path("app_a")).unwrap();
    h.lvs.borrow_mut().remove("vg0/vm_app_a_home");
    vm::create(&f.env, &h, &opts("app_c")).unwrap();
    let cid = |n: &str| t1::parse_kv(&RealHost.run(&[f.env.lib.join("katmate-t1-read").to_str().unwrap(), n]).unwrap()).unwrap()["cid"].clone();
    assert_eq!((cid("app_b"), cid("app_c")), ("33".to_string(), "32".to_string()));
}

#[test]
fn create_refusals_leave_nothing() {
    let f = Fixture::new();
    let before = fs::read_dir(&f.env.etc_vm).unwrap().count();
    let refuse = |h: &Fake, o: &CreateOpts, want: &str| {
        let e = vm::create(&f.env, h, o).unwrap_err();
        assert!(e.contains(want), "{e}");
        assert!(!f.env.t1_path(&o.name).exists() || o.name == "app_web", "{e}");
        assert!(!h.called("lvcreate") && !h.called("qemu-img"), "{e}");
    };
    refuse(&Fake::new(), &opts("cu4a"), "does not begin with app_");
    refuse(&Fake::new(), &opts("app_web"), "is there already");
    let mut o = opts("app_x");
    o.mem = "2GB".into();
    refuse(&Fake::new(), &o, "--mem");

    fs::write(f.env.delta_path("app_x"), b"").unwrap();
    refuse(&Fake::new(), &opts("app_x"), "a leftover");
    fs::remove_file(f.env.delta_path("app_x")).unwrap();
    fs::create_dir(f.env.d_path("app_x")).unwrap();
    refuse(&Fake::new(), &opts("app_x"), "exists without a T1 file");
    fs::remove_dir(f.env.d_path("app_x")).unwrap();

    let mut h = Fake::new();
    h.check_image = Err("katmate-check-image --layer web exited 1: [katmate-check-image] FATAL: layer 'web' is stale".into());
    refuse(&h, &opts("app_x"), "layer 'web' refused: katmate-check-image --layer web exited 1: [katmate-check-image] FATAL: layer 'web' is stale");
    h.check_image = Ok("APP_LV=vg0/vm_app_web\n".into());
    h.fail_on = Some("katmate-activate-lvs".into());
    refuse(&h, &opts("app_x"), "layer 'web' refused");

    h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_x_home".into());
    refuse(&h, &opts("app_x"), "vg0/vm_app_x_home exists: a kept home");
    let mut o = opts("app_y");
    o.reuse_home = true;
    refuse(&Fake::new(), &o, "no home LV vm_app_y_home");
    h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_y_home".into());
    h.blkid = "xfs\n".into();
    refuse(&h, &o, "TYPE 'xfs', not ext4");
    h.lvs.borrow_mut().insert("vg1/vm_app_y_home".into());
    refuse(&h, &o, "more than one volume group");

    // A CID carried twice in the tree stops the choice.
    fs::write(f.env.t1_path("app_dup"), "class = \"app\"\ncid = 21\n").unwrap();
    refuse(&Fake::new(), &opts("app_x"), "cid 21 is carried by more than one T1 file");
    fs::remove_file(f.env.t1_path("app_dup")).unwrap();

    assert_eq!(fs::read_dir(&f.env.etc_vm).unwrap().count(), before);
    assert_eq!(fs::read_dir(&f.env.instances).unwrap().count(), 0);
}

/// Each step after the T1 write fails in turn; what was made is undone in
/// reverse, and the tree is as before.
#[test]
fn create_rolls_back_in_reverse() {
    let cases: [(&str, &[&str]); 8] = [
        ("katmate-t1-read app_r", &["removed T1"]),
        ("lvcreate", &["removed T1"]),
        ("udevadm", &["lvremove", "removed T1"]),
        ("mkfs.ext4", &["lvremove", "removed T1"]),
        ("mount", &["lvremove", "removed T1"]),
        ("install", &["lvremove", "removed T1"]),
        ("umount", &["lvremove", "removed T1"]),
        ("qemu-img", &["removed delta", "lvremove", "removed T1"]),
    ];
    for (step, want) in cases {
        let f = Fixture::new();
        let mut h = Fake::new();
        h.fail_on = Some(step.into());
        let e = vm::create(&f.env, &h, &opts("app_r")).unwrap_err();
        let undone = e.split("Undone, in reverse: ").nth(1).unwrap_or_else(|| panic!("{step}: {e}"));
        let got: Vec<&str> = undone
            .split("; ")
            .map(|s| {
                if s.starts_with("lvremove vg0/vm_app_r_home") {
                    "lvremove"
                } else if s.contains("app_r.toml") {
                    "removed T1"
                } else if s.contains("app_r.qcow2") {
                    "removed delta"
                } else {
                    s
                }
            })
            .collect();
        assert_eq!(got, want, "{step}: {e}");
        assert!(!f.env.t1_path("app_r").exists(), "{step}");
        assert!(!f.env.delta_path("app_r").exists(), "{step}");
        assert!(!h.lvs.borrow().contains("vg0/vm_app_r_home"), "{step}");
        assert!(!f.env.run_dir.join("katmate-vm/app_r").exists(), "{step}: mount point left");
        if matches!(step, "install" | "umount") {
            assert!(h.called("umount"), "{step}: not unmounted");
        }
    }
}

#[test]
fn read_back_mismatch_undoes_the_write() {
    for (from, to, want) in [
        ("cid=32\n", "cid=33\n", "cid: wrote '32', read '33'"),
        ("netvm=netvm\n", "", "netvm: wrote 'netvm', read nothing"),
        ("vcpus=2\n", "vcpus=2\nextra=1\n", "extra: not written, read '1'"),
    ] {
        let f = Fixture::new();
        let mut h = Fake::new();
        h.tamper = Some((from, to));
        let e = vm::create(&f.env, &h, &opts("app_m")).unwrap_err();
        assert!(e.contains("does not read back as written") && e.contains(want), "{e}");
        assert!(!f.env.t1_path("app_m").exists() && !h.called("lvcreate"), "{e}");
    }
}

#[test]
fn reuse_home_attaches_and_never_removes_it() {
    let f = Fixture::new();
    let mut h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_k_home".into());
    let mut o = opts("app_k");
    o.reuse_home = true;
    h.fail_on = Some("qemu-img".into());
    let e = vm::create(&f.env, &h, &o).unwrap_err();
    assert!(!e.contains("lvremove") && !h.called("lvremove"), "{e}");
    assert!(h.lvs.borrow().contains("vg0/vm_app_k_home"));
    assert!(!f.env.t1_path("app_k").exists());

    h.fail_on = None;
    vm::create(&f.env, &h, &o).unwrap();
    assert!(h.called("blkid -o value -s TYPE /dev/vg0/vm_app_k_home"));
    assert!(!h.called("lvcreate") && !h.called("mkfs.ext4") && !h.called("mount"));
}

// --- --home-size (hs1) --------------------------------------------------------

fn args(a: &[&str]) -> Vec<String> {
    a.iter().map(|s| s.to_string()).collect()
}

fn home_line(name: &str) -> Vec<String> {
    let want = format!("[katmate-vm] home vg0/vm_{name}_home: ");
    vm::LOGGED.with(|l| l.borrow().iter().filter(|x| x.starts_with(&want)).cloned().collect())
}

#[test]
fn home_size_pattern() {
    for (ok, n) in [("1G", 1), ("3G", 3), ("40G", 40), ("700G", 700)] {
        assert_eq!(vm::check_home_size(ok), Ok(n), "{ok}");
    }
    for bad in ["0G", "1.5G", "512M", "3", "-1G", "", "G", "03G", "3g", "3 G", "+3G", "3GG", "99999999999999999999G"] {
        let e = vm::check_home_size(bad).unwrap_err();
        assert!(e.starts_with(&format!("--home-size '{bad}' must be")), "{bad}: {e}");
    }
}

#[test]
fn home_size_parsing() {
    let o = crate::parse_create(&args(&["app_a", "--layer", "web"])).unwrap();
    assert_eq!(o.home_size, "10G");
    let o = crate::parse_create(&args(&["app_a", "--home-size", "3G", "--layer", "web"])).unwrap();
    assert_eq!(o.home_size, "3G");
    // The value is passed on as given; create checks it, as it checks --mem.
    let o = crate::parse_create(&args(&["app_a", "--layer", "web", "--home-size", "1.5G"])).unwrap();
    assert_eq!(o.home_size, "1.5G");
    for (a, want) in [
        (&["app_a", "--layer", "web", "--reuse-home", "--home-size", "3G"][..], "--home-size with --reuse-home"),
        (&["app_a", "--home-size", "3G", "--layer", "web", "--reuse-home"][..], "--home-size with --reuse-home"),
        (&["app_a", "--layer", "web", "--reuse-home", "--home-size", "10G"][..], "--home-size with --reuse-home"),
        (&["app_a", "--layer", "web", "--home-size", "3G", "--home-size", "4G"][..], "--home-size given twice"),
        (&["app_a", "--layer", "web", "--home-size"][..], "--home-size needs a value"),
    ] {
        let e = crate::parse_create(&args(a)).err().unwrap_or_else(|| panic!("{a:?} accepted"));
        assert!(e.starts_with(want), "{a:?}: {e}");
    }
    assert!(crate::parse_create(&args(&["app_a", "--layer", "web", "--reuse-home"])).unwrap().reuse_home);
}

#[test]
fn home_size_default_and_chosen() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_d")).unwrap();
    assert!(h.called("lvcreate -q -V 10G -T vg0/vm_pool -n vm_app_d_home"));
    assert!(h.called("lvs --noheadings --units b --nosuffix -o lv_size vg0/vm_pool"));
    let l = home_line("app_d");
    assert!(l.len() == 1 && l[0].starts_with("[katmate-vm] home vg0/vm_app_d_home: 10G thin in vm_pool, "), "{l:?}");

    let h = Fake::new();
    let mut o = opts("app_s");
    o.home_size = "3G".into();
    vm::create(&f.env, &h, &o).unwrap();
    assert!(h.called("lvcreate -q -V 3G -T vg0/vm_pool -n vm_app_s_home"));
    let l = home_line("app_s");
    assert!(l.len() == 1 && l[0].starts_with("[katmate-vm] home vg0/vm_app_s_home: 3G thin in vm_pool, "), "{l:?}");
    // The pool is read before anything is written; no T1 key carries the size.
    let calls = h.calls();
    let pos = |p: &str| calls.iter().position(|c| c.starts_with(p)).unwrap();
    assert!(pos("lvs --noheadings --units b") < pos("katmate-activate-lvs"));
    assert!(!fs::read_to_string(f.env.t1_path("app_s")).unwrap().contains("3G"));
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());
    assert_eq!(journal_lines(&h), [format!("logger -t katmate-vm -- create app_s (CID 33, invoked by {by}): created")]);
}

/// A bad value is refused as a bad --mem is: an error before the lock, one
/// `refused` journal line, nothing written.
#[test]
fn home_size_refusals_leave_nothing() {
    let f = Fixture::new();
    let before = fs::read_dir(&f.env.etc_vm).unwrap().count();
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());
    let refused = |o: &CreateOpts, h: &Fake| -> String {
        let e = vm::create(&f.env, h, o).unwrap_err();
        assert!(!f.env.t1_path(&o.name).exists(), "{e}");
        assert!(!h.called("lvcreate") && !h.called("mkfs.ext4") && !h.called("qemu-img") && !h.called("katmate-generate-menu"), "{e}");
        assert_eq!(journal_lines(h), [format!("logger -t katmate-vm -- create {} (CID -, invoked by {by}): refused: {e}", o.name)]);
        e
    };
    let mut m = opts("app_x");
    m.mem = "2GB".into();
    let h = Fake::new();
    assert!(refused(&m, &h).starts_with("--mem '2GB'"));
    let besides_journal = |h: &Fake| -> Vec<String> { h.calls().into_iter().filter(|c| !c.starts_with("logger")).collect() };
    assert_eq!(besides_journal(&h), Vec::<String>::new());
    assert!(!f.env.run_dir.join("launch").exists(), "--mem refused after the lock");
    for bad in ["0G", "1.5G", "512M", "3", "-1G", ""] {
        let mut o = opts("app_x");
        o.home_size = bad.into();
        let h = Fake::new();
        assert!(refused(&o, &h).starts_with(&format!("--home-size '{bad}' must be")), "{bad}");
        assert_eq!(besides_journal(&h), Vec::<String>::new(), "{bad}: not refused where --mem is");
        assert!(!f.env.run_dir.join("launch").exists(), "{bad}: refused after the lock");
    }

    // Larger than the pool: refused after the pool is read, before the layer
    // chain is activated. Equal to it is accepted (overcommit stays).
    let mut o = opts("app_x");
    o.home_size = "701G".into();
    let h = Fake::new();
    let e = refused(&o, &h);
    assert_eq!(e, "home size 701G is larger than the thin pool vg0/vm_pool (751619276800 bytes)");
    assert!(h.called("lvs --noheadings --units b --nosuffix -o lv_size vg0/vm_pool") && !h.called("katmate-activate-lvs"));
    let mut h = Fake::new();
    h.pool_size = "  5368709120\n".into();
    let e = refused(&opts("app_x"), &h);
    assert!(e.starts_with("home size 10G is larger than the thin pool"), "{e}");
    h = Fake::new();
    h.pool_size = "  700.00g\n".into();
    assert!(refused(&opts("app_x"), &h).contains("not a number of bytes"));

    assert_eq!(fs::read_dir(&f.env.etc_vm).unwrap().count(), before);
    assert_eq!(fs::read_dir(&f.env.instances).unwrap().count(), 0);

    let mut o = opts("app_eq");
    o.home_size = "700G".into();
    let h = Fake::new();
    vm::create(&f.env, &h, &o).unwrap();
    assert!(h.called("lvcreate -q -V 700G -T vg0/vm_pool -n vm_app_eq_home"));
}

#[test]
fn reuse_home_and_provision_do_not_read_the_pool() {
    let f = Fixture::new();
    let h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_k_home".into());
    let mut o = opts("app_k");
    o.reuse_home = true;
    vm::create(&f.env, &h, &o).unwrap();
    assert!(!h.called("lvs --noheadings --units b") && !h.called("lvcreate"));

    let h = Fake::new();
    vm::provision(&f.env, &h, "app_sandbox").unwrap();
    assert!(h.called("lvcreate -q -V 10G -T vg0/vm_pool -n vm_app_sandbox_home"));
    assert!(!h.called("lvs --noheadings --units b"));
    let l = home_line("app_sandbox");
    assert!(l.len() == 1 && l[0].starts_with("[katmate-vm] home vg0/vm_app_sandbox_home: 10G thin in vm_pool, "), "{l:?}");
}

#[test]
fn create_waits_for_the_launch_lock() {
    let f = Fixture::new();
    let _held = vm::launch_lock(&f.env).unwrap();
    let e = vm::create(&f.env, &Fake::new(), &opts("app_l")).unwrap_err();
    assert!(e.contains("has held") && e.contains("launch/lock"), "{e}");
    let e = vm::delete(&f.env, &Fake::new(), "app_web", false).unwrap_err();
    assert!(e.contains("has held"), "{e}");
}

/// A SIGHUP raised inside the window is handled only after it closes; one
/// raised before the window (the control) is handled at once. Subcases
/// run in sequence on one thread, so the counter is this test's alone.
#[test]
fn signals_inside_the_window_are_deferred() {
    // SAFETY: installs a handler that only bumps an atomic.
    unsafe { libc::signal(libc::SIGHUP, on_hup as extern "C" fn(libc::c_int) as libc::sighandler_t) };
    let f = Fixture::new();
    let run = |at: &'static str, fail: Option<&str>, del: bool| -> (usize, usize) {
        let mut h = Fake::new();
        h.hup_at = Some(at);
        h.fail_on = fail.map(String::from);
        h.answers = answers(&["app_s"]);
        let before = HUPS.load(Ordering::SeqCst);
        let _ = if del { vm::delete(&f.env, &h, "app_s", true) } else { vm::create(&f.env, &h, &opts("app_s")) };
        let seen = h.hups_seen_at_raise.borrow().unwrap_or_else(|| panic!("{at}: never raised"));
        (seen - before, HUPS.load(Ordering::SeqCst) - before)
    };
    assert_eq!(run("katmate-check-image", None, false), (1, 1), "control: before the window, handled at once");
    let _ = vm::delete(&f.env, &Fake::new(), "app_s", false);
    assert_eq!(run("mkfs.ext4", None, false), (0, 1), "create: deferred until create finished");
    let _ = vm::delete(&f.env, &Fake::new(), "app_s", false);
    assert_eq!(run("qemu-img", Some("qemu-img"), false), (0, 1), "create: deferred until the undo ran");
    let h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_s_home".into());
    vm::create(&f.env, &h, &{
        let mut o = opts("app_s");
        o.reuse_home = true;
        o
    })
    .unwrap();
    // delete --purge: the window is from the T1 removal to the lvremove.
    let mut h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_s_home".into());
    h.hup_at = Some("lvremove");
    h.answers = answers(&["app_s"]);
    let before = HUPS.load(Ordering::SeqCst);
    vm::delete(&f.env, &h, "app_s", true).unwrap();
    assert_eq!((h.hups_seen_at_raise.borrow().unwrap() - before, HUPS.load(Ordering::SeqCst) - before), (0, 1), "delete: deferred");
}

#[test]
fn one_journal_line_per_outcome() {
    let f = Fixture::new();
    let journal = |h: &Fake| -> Vec<String> { h.calls().into_iter().filter(|c| c.starts_with("logger")).collect() };
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());

    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_j")).unwrap();
    assert_eq!(journal(&h), [format!("logger -t katmate-vm -- create app_j (CID 32, invoked by {by}): created")]);

    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_j")).unwrap_err();
    let j = journal(&h);
    assert!(j.len() == 1 && j[0].starts_with(&format!("logger -t katmate-vm -- create app_j (CID -, invoked by {by}): refused: ")), "{j:?}");

    let mut h = Fake::new();
    h.fail_on = Some("mkfs.ext4".into());
    vm::create(&f.env, &h, &opts("app_u")).unwrap_err();
    let j = journal(&h);
    assert!(j.len() == 1 && j[0].contains("create app_u (CID 33, ") && j[0].contains("): undone: ") && j[0].contains("Undone, in reverse"), "{j:?}");

    let h = Fake::new();
    vm::delete(&f.env, &h, "app_j", false).unwrap();
    assert_eq!(journal(&h), [format!("logger -t katmate-vm -- delete app_j (CID 32, invoked by {by}): deleted")]);

    let mut h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_j_home".into());
    h.answers = answers(&["app_j"]);
    vm::delete(&f.env, &h, "app_j", true).unwrap();
    assert_eq!(journal(&h), [format!("logger -t katmate-vm -- delete app_j (CID -, invoked by {by}): purged")]);

    let h = Fake::new();
    vm::delete(&f.env, &h, "app_j", false).unwrap_err();
    let j = journal(&h);
    assert!(j.len() == 1 && j[0].contains("delete app_j (CID -, ") && j[0].contains("): refused: no T1 file"), "{j:?}");
}

// --- delete -------------------------------------------------------------------

#[test]
fn delete_keeps_the_home_by_default() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_d")).unwrap();
    vm::delete(&f.env, &h, "app_d", false).unwrap();
    assert!(!f.env.t1_path("app_d").exists());
    assert!(!f.env.delta_path("app_d").exists());
    assert!(h.lvs.borrow().contains("vg0/vm_app_d_home"));
    assert!(!h.called("lvremove"));

    // The kept home shows, then comes back with --reuse-home, then goes.
    let (rows, errors) = vm::status(&f.env, &h, None).unwrap();
    assert!(errors.is_empty());
    assert!(rows.iter().any(|r| r.name == "app_d" && r.home == "vg0/vm_app_d_home (kept home)"));
    let mut o = opts("app_d");
    o.reuse_home = true;
    vm::create(&f.env, &h, &o).unwrap();
    let mut h2 = Fake::new();
    h2.lvs = h.lvs;
    h2.answers = answers(&["app_d"]);
    vm::delete(&f.env, &h2, "app_d", true).unwrap();
    assert!(!h2.lvs.borrow().contains("vg0/vm_app_d_home"));
    assert!(h2.called("lvremove -q -y vg0/vm_app_d_home"));
}

#[test]
fn delete_refuses_a_running_or_linked_instance() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_run")).unwrap();
    let refuse = |want: &str| {
        let e = vm::delete(&f.env, &h, "app_run", false).unwrap_err();
        assert!(e.contains(want) && e.contains("katmate-launch --stop app_run"), "{e}");
        assert!(f.env.t1_path("app_run").exists() && f.env.delta_path("app_run").exists());
    };
    for st in ["active", "activating", "deactivating", "reloading"] {
        f.unit("katmate-app-routed@app_run.service", st);
        refuse(&format!("katmate-app-routed@app_run.service is '{st}'"));
    }
    f.unit("katmate-app-routed@app_run.service", "failed");
    f.unit("katmate-app-offline@app_run.service", "active");
    refuse("katmate-app-offline@app_run.service is 'active'");
    f.unit("katmate-app-offline@app_run.service", "inactive");
    // A stale owner (unit not running) still holds the link: --stop withdraws it.
    f.owner("netvm", "03", "app_run", 1007);
    refuse("holds slot 03 of netVM 'netvm' (LINK_ID 1007)");
    fs::remove_file(f.env.run_dir.join("link/netvm/03/owner")).unwrap();
    f.owner("netvm2", "00", "app_run", 1000);
    refuse("holds slot 00 of netVM 'netvm2'");
    fs::remove_file(f.env.run_dir.join("link/netvm2/00/owner")).unwrap();
    vm::delete(&f.env, &h, "app_run", false).unwrap();
}

#[test]
fn delete_refusals() {
    let f = Fixture::new();
    let h = Fake::new();
    let e = |name: &str, purge: bool, h: &Fake| vm::delete(&f.env, h, name, purge).unwrap_err();
    assert!(e("netvm", false, &h).contains("does not begin with app_"));
    assert!(e("gw_w2", true, &h).contains("does not begin with app_"));
    assert!(e("app_none", false, &h).contains("there is no instance 'app_none'"));
    assert!(e("app_none", true, &h).contains("no home LV vm_app_none_home"));

    fs::write(f.env.t1_path("app_sys"), "class = \"sys\"\ncid = 9\n").unwrap();
    assert!(e("app_sys", false, &h).contains("class = 'sys'"));
    fs::remove_file(f.env.t1_path("app_sys")).unwrap();

    fs::create_dir(f.env.d_path("app_web")).unwrap();
    assert!(e("app_web", false, &h).contains("app_web.d exists"));
    fs::remove_dir(f.env.d_path("app_web")).unwrap();

    // --purge: a terminal and the exact name, or nothing is removed.
    let mut h = Fake::new();
    h.tty = false;
    assert!(e("app_web", true, &h).contains("stdin is not one"));
    h.tty = true;
    h.answers = answers(&["app_we"]);
    assert!(e("app_web", true, &h).contains("'app_we' is not 'app_web'"));
    assert!(f.env.t1_path("app_web").exists());
    assert!(h.lvs.borrow().contains("vg0/vm_app_web_home") && !h.called("lvremove"));

    // A kept home with a leftover delta is not --purge's to clean.
    h.lvs.borrow_mut().insert("vg0/vm_app_left_home".into());
    fs::write(f.env.delta_path("app_left"), b"").unwrap();
    assert!(e("app_left", true, &h).contains("app_left.qcow2 exists without a T1 file"));
}

#[test]
fn purge_of_a_kept_home_without_t1() {
    let f = Fixture::new();
    let mut h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_app_kept_home".into());
    h.lvs.borrow_mut().insert("vg0/vm_gw_w2_home".into());
    h.answers = answers(&["app_kept"]);
    vm::delete(&f.env, &h, "app_kept", true).unwrap();
    assert!(!h.lvs.borrow().contains("vg0/vm_app_kept_home"));
    assert!(h.lvs.borrow().contains("vg0/vm_gw_w2_home"));
}

#[test]
fn purge_flushes_before_every_prompt_and_asks_again_on_empty() {
    let f = Fixture::new();
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());
    let prompt = "ask This removes vg0/vm_app_q_home, the /home of app_q, for good. Type the instance name to confirm: ";
    let tty = |h: &Fake| -> Vec<String> { h.calls().into_iter().filter(|c| c == "flush" || c.starts_with("ask ")).collect() };
    let fp = |n: usize| -> Vec<String> { (0..n).flat_map(|_| ["flush".to_string(), prompt.to_string()]).collect() };
    let journal = |h: &Fake| -> Vec<String> { h.calls().into_iter().filter(|c| c.starts_with("logger")).collect() };
    let purge = |script: &[&str], errno: Option<i32>| {
        let mut h = Fake::new();
        vm::create(&f.env, &h, &opts("app_q")).unwrap();
        h.calls.borrow_mut().clear();
        h.answers = answers(script);
        h.flush_errno = errno;
        let r = vm::delete(&f.env, &h, "app_q", true);
        (h, r)
    };
    let intact = |h: &Fake| {
        assert!(f.env.t1_path("app_q").exists() && f.env.delta_path("app_q").exists());
        assert!(h.lvs.borrow().contains("vg0/vm_app_q_home") && !h.called("lvremove"));
        vm::delete(&f.env, &Fake::new(), "app_q", false).unwrap();
    };

    let (h, r) = purge(&["app_q"], None);
    r.unwrap();
    assert_eq!(tty(&h), fp(1));
    assert!(h.called("lvremove -q -y vg0/vm_app_q_home") && !f.env.t1_path("app_q").exists());

    let (h, r) = purge(&["", "", "app_q"], None);
    r.unwrap();
    assert_eq!(tty(&h), fp(3));
    assert!(h.called("lvremove -q -y vg0/vm_app_q_home"));

    let (h, r) = purge(&["", "", ""], None);
    let e = r.unwrap_err();
    assert_eq!(e, "3 empty answers to the prompt; nothing was removed");
    assert_eq!(tty(&h), fp(3));
    assert_eq!(journal(&h), [format!("logger -t katmate-vm -- delete app_q (CID 32, invoked by {by}): refused: {e}")]);
    intact(&h);

    let (h, r) = purge(&["app_x"], None);
    assert_eq!(r.unwrap_err(), "'app_x' is not 'app_q'; nothing was removed");
    assert_eq!(tty(&h), fp(1));
    intact(&h);

    let (h, r) = purge(&["", "app_x"], None);
    assert!(r.unwrap_err().contains("'app_x' is not 'app_q'"));
    assert_eq!(tty(&h), fp(2));
    intact(&h);

    // A failing flush never blocks the delete; only ENOTTY is silent.
    for errno in [libc::ENOTTY, libc::EIO] {
        let (h, r) = purge(&["", "app_q"], Some(errno));
        r.unwrap();
        assert_eq!(tty(&h), fp(2), "errno {errno}");
        assert!(h.called("lvremove -q -y vg0/vm_app_q_home"));
    }
    assert_eq!(vm::flush_warning(Ok(())), None);
    assert_eq!(vm::flush_warning(Err(std::io::Error::from_raw_os_error(libc::ENOTTY))), None);
    let w = vm::flush_warning(Err(std::io::Error::from_raw_os_error(libc::EIO))).unwrap();
    assert!(w.starts_with("cannot discard typeahead before the prompt (") && w.ends_with("); asking anyway"), "{w}");
}

#[test]
fn exit_3_message_has_one_full_stop() {
    let tail = ". The instance stays as it is; recover with 'katmate-vm menu'";
    for why in ["katmate-generate-menu exited 1: no meta.", "katmate-generate-menu exited 1: no meta"] {
        let m = crate::menu_not_updated(why);
        assert_eq!(m, format!("[katmate-vm] MENU: the launcher's entries were not updated: katmate-generate-menu exited 1: no meta{tail}"));
        assert!(!m.contains(".."), "{m}");
    }
}

// --- provision ----------------------------------------------------------------

#[test]
fn provision_makes_home_and_delta_and_never_touches_t1() {
    let f = Fixture::new();
    let h = Fake::new();
    let t1p = f.env.t1_path("app_sandbox");
    let before = fs::read(&t1p).unwrap();
    vm::provision(&f.env, &h, "app_sandbox").unwrap();
    assert_eq!(fs::read(&t1p).unwrap(), before);
    assert_eq!(mode(&f.env.delta_path("app_sandbox")), 0o644);
    assert!(h.lvs.borrow().contains("vg0/vm_app_sandbox_home"));
    assert!(h.called("lvcreate -q -V 10G -T vg0/vm_pool -n vm_app_sandbox_home"));
    assert!(h.called("katmate-check-image --layer web") && h.called("katmate-activate-lvs --layer web"));
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());
    let j: Vec<String> = h.calls().into_iter().filter(|c| c.starts_with("logger")).collect();
    assert_eq!(j, [format!("logger -t katmate-vm -- provision app_sandbox (CID 25, invoked by {by}): provisioned")]);
}

#[test]
fn provision_refusals() {
    let f = Fixture::new();
    let e = |name: &str, h: &Fake| {
        let e = vm::provision(&f.env, h, name).unwrap_err();
        assert!(!h.called("lvcreate") && !h.called("qemu-img"), "{e}");
        e
    };
    assert!(e("netvm", &Fake::new()).contains("does not begin with app_"));
    assert!(e("app_none", &Fake::new()).contains("no T1 file"));
    assert!(e("app_web", &Fake::new()).contains("vg0/vm_app_web_home exists"));
    fs::write(f.env.t1_path("app_sys"), "class = \"sys\"\ncid = 9\n").unwrap();
    assert!(e("app_sys", &Fake::new()).contains("class = 'sys'"));
    fs::remove_file(f.env.t1_path("app_sys")).unwrap();
    fs::write(f.env.t1_path("app_eph"), "class = \"app\"\ncid = 40\nmanifest = \"web\"\npersistence = \"ephemeral\"\n").unwrap();
    assert!(e("app_eph", &Fake::new()).contains("persistence = 'ephemeral'"));
    fs::remove_file(f.env.t1_path("app_eph")).unwrap();
    fs::create_dir(f.env.d_path("app_sandbox")).unwrap();
    assert!(e("app_sandbox", &Fake::new()).contains("app_sandbox.d exists"));
    fs::remove_dir(f.env.d_path("app_sandbox")).unwrap();
    fs::write(f.env.delta_path("app_sandbox"), b"").unwrap();
    assert!(e("app_sandbox", &Fake::new()).contains("overwrites none"));
    fs::remove_file(f.env.delta_path("app_sandbox")).unwrap();
    fs::write(f.env.t1_path("app_dup"), "class = \"app\"\ncid = 25\n").unwrap();
    assert!(e("app_sandbox", &Fake::new()).contains("cid 25 is carried by more than one T1 file"));
    fs::remove_file(f.env.t1_path("app_dup")).unwrap();
    let mut h = Fake::new();
    h.check_image = Err("katmate-check-image --layer web exited 1: [katmate-check-image] FATAL: layer 'web' is stale".into());
    assert!(e("app_sandbox", &h).contains("layer 'web' refused"));
}

#[test]
fn provision_undoes_only_what_it_made() {
    for (step, want_lvremove) in [("mkfs.ext4", true), ("qemu-img", true), ("lvcreate", false)] {
        let f = Fixture::new();
        let mut h = Fake::new();
        h.fail_on = Some(step.into());
        let before = fs::read(f.env.t1_path("app_sandbox")).unwrap();
        let e = vm::provision(&f.env, &h, "app_sandbox").unwrap_err();
        assert!(e.contains("Undone, in reverse"), "{step}: {e}");
        assert_eq!(h.called("lvremove -q -y vg0/vm_app_sandbox_home"), want_lvremove, "{step}: {e}");
        assert!(!h.lvs.borrow().contains("vg0/vm_app_sandbox_home"), "{step}");
        assert!(!f.env.delta_path("app_sandbox").exists(), "{step}");
        assert_eq!(fs::read(f.env.t1_path("app_sandbox")).unwrap(), before, "{step}: T1 changed");
        let j: Vec<String> = h.calls().into_iter().filter(|c| c.starts_with("logger")).collect();
        assert!(j.len() == 1 && j[0].contains("provision app_sandbox (CID 25, ") && j[0].contains("): undone: "), "{j:?}");
    }
}

#[test]
fn a_failing_logger_fails_nothing() {
    let f = Fixture::new();
    let mut h = Fake::new();
    h.fail_on = Some("logger".into());
    vm::create(&f.env, &h, &opts("app_nolog")).unwrap();
    vm::provision(&f.env, &h, "app_sandbox").unwrap();
    vm::delete(&f.env, &h, "app_nolog", false).unwrap();
    assert_eq!(h.calls().iter().filter(|c| c.starts_with("logger")).count(), 3);
}

// --- status -------------------------------------------------------------------

#[test]
fn status_rows() {
    let f = Fixture::new();
    let h = Fake::new();
    h.lvs.borrow_mut().insert("vg0/vm_gw_w2_home".into());
    h.lvs.borrow_mut().insert("vg0/vm_app_kept_home".into());
    f.unit("katmate-app-routed@app_web.service", "active");
    f.owner("netvm", "00", "app_web", 1004);
    let (rows, errors) = vm::status(&f.env, &h, None).unwrap();
    assert!(errors.is_empty(), "{errors:?}");
    let names: Vec<&str> = rows.iter().map(|r| r.name.as_str()).collect();
    // Five class = app T1 files (netvm is class = sys), then the kept homes.
    assert_eq!(names, ["app_personal", "app_sandbox", "app_vault", "app_web", "app_work", "app_kept", "gw_w2"]);
    let web = &rows[3];
    assert_eq!(
        (web.cid.as_str(), web.layer.as_str(), web.netvm.as_str(), web.unit.as_str(), web.slot.as_str(), web.link_id.as_str(), web.home.as_str()),
        ("21", "web", "netvm", "active", "00", "1004", "vg0/vm_app_web_home")
    );
    let vault = &rows[2];
    assert_eq!((vault.netvm.as_str(), vault.unit.as_str(), vault.slot.as_str(), vault.home.as_str()), ("offline", "inactive", "-", "absent"));
    assert_eq!(rows[5].home, "vg0/vm_app_kept_home (kept home)");

    let (one, _) = vm::status(&f.env, &h, Some("app_web")).unwrap();
    assert_eq!(one, vec![web.clone()]);
    let (one, _) = vm::status(&f.env, &h, Some("app_kept")).unwrap();
    assert_eq!(one.len(), 1);
    assert!(vm::status(&f.env, &h, Some("app_none")).unwrap_err().contains("no instance 'app_none'"));
    assert!(vm::status(&f.env, &h, Some("netvm")).unwrap_err().contains("not an AppVM"));
    assert!(vm::header().starts_with("NAME"));

    // An unreadable T1 file is an error line; the others still show.
    fs::write(f.env.t1_path("app_bad"), "class = \"app\"\nclass = \"app\"\n").unwrap();
    let (rows, errors) = vm::status(&f.env, &h, None).unwrap();
    assert_eq!(rows.len(), 7);
    assert!(errors.len() == 1 && errors[0].contains("duplicate key 'class'"), "{errors:?}");
}

// --- menu (cu5) ---------------------------------------------------------------

fn apps(f: &Fixture) -> PathBuf {
    f.env.desktop.join("applications")
}

/// Each file of `d` as (name, mode, bytes), sorted.
fn snapshot(d: &Path) -> Vec<(String, u32, Vec<u8>)> {
    let mut v: Vec<_> = fs::read_dir(d)
        .unwrap()
        .map(|e| {
            let p = e.unwrap().path();
            (p.file_name().unwrap().to_string_lossy().into_owned(), mode(&p), fs::read(&p).unwrap())
        })
        .collect();
    v.sort();
    v
}

fn listing(d: &Path) -> Vec<String> {
    snapshot(d).into_iter().map(|(n, _, _)| n).collect()
}

fn journal_lines(h: &Fake) -> Vec<String> {
    h.calls().into_iter().filter(|c| c.starts_with("logger")).collect()
}

#[test]
fn menu_on_a_missing_directory_is_the_generator_set() {
    let f = Fixture::new();
    f.provisioned();
    let h = Fake::new();
    assert!(!f.env.desktop.exists());
    vm::menu(&f.env, &h).unwrap();
    let d = apps(&f);
    assert_eq!((mode(&f.env.desktop), mode(&d)), (0o755, 0o755));
    let got = snapshot(&d);
    assert_eq!(got.len(), 16);
    assert!(got.iter().all(|(_, m, _)| *m == 0o644));
    assert!(!f.env.desktop.join("applications.new").exists());
    // The set the generator writes by hand, byte for byte.
    let by_hand = f.root.join("by-hand");
    let gen = f.env.lib.join("katmate-generate-menu");
    RealHost.run(&[gen.to_str().unwrap(), f.env.etc_vm.to_str().unwrap(), f.env.t2.to_str().unwrap(), by_hand.to_str().unwrap()]).unwrap();
    assert_eq!(got, snapshot(&by_hand));
    let j = journal_lines(&h);
    assert!(j.len() == 1 && j[0].contains("-- menu (invoked by ") && j[0].contains("): updated: [katmate-generate-menu] 15 entries for 5 instances"), "{j:?}");
}

#[test]
fn menu_replaces_an_existing_directory_whole() {
    let f = Fixture::new();
    f.provisioned();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    let first = snapshot(&apps(&f));
    let ino = fs::metadata(apps(&f)).unwrap().ino();
    let old = f.env.desktop.join("applications.old");
    assert!(!old.exists(), "no swap yet, so no old set");
    // A reader that opened the live directory before the swap.
    let opened = fs::read_dir(apps(&f)).unwrap();
    fs::remove_file(f.env.t1_path("app_work")).unwrap();
    vm::menu(&f.env, &h).unwrap();
    let names = listing(&apps(&f));
    assert_eq!(names.len(), 13);
    assert!(!names.iter().any(|n| n.contains("app_work")), "{names:?}");
    assert_ne!(fs::metadata(apps(&f)).unwrap().ino(), ino, "not a new directory");
    assert!(!f.env.desktop.join("applications.new").exists());
    // H2 ruling 1: the old set stays whole as applications.old until the next update.
    assert_eq!(fs::metadata(&old).unwrap().ino(), ino);
    assert_eq!(snapshot(&old), first);
    assert_eq!(opened.count(), 16, "the reader's directory was emptied under it");

    fs::remove_file(f.env.t1_path("app_vault")).unwrap();
    vm::menu(&f.env, &h).unwrap();
    assert_eq!(listing(&apps(&f)).len(), 10);
    assert_eq!(listing(&old).len(), 13, "the previous .old was not replaced");
    let base: Vec<String> = fs::read_dir(&f.env.desktop).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
    assert_eq!(base.len(), 2, "{base:?}");
}

#[test]
fn menu_removes_a_stale_new_directory() {
    for live_first in [false, true] {
        let f = Fixture::new();
        f.provisioned();
        let h = Fake::new();
        if live_first {
            vm::menu(&f.env, &h).unwrap();
        }
        let stale = f.env.desktop.join("applications.new");
        fs::create_dir_all(stale.join("sub")).unwrap();
        fs::write(stale.join("km-00-app_old-foot.desktop"), b"stale").unwrap();
        vm::menu(&f.env, &h).unwrap();
        assert!(!stale.exists(), "live_first={live_first}");
        let names = listing(&apps(&f));
        assert!(names.len() == 16 && !names.iter().any(|n| n.contains("app_old")), "live_first={live_first}: {names:?}");
    }
}

/// A generation that fails before or after writing its first file, a live
/// path that is not a directory, a held lock: the live set stays as it was,
/// and no applications.new is left.
#[test]
fn menu_failures_leave_the_live_set() {
    let f = Fixture::new();
    f.provisioned();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    let before = snapshot(&apps(&f));
    let new = f.env.desktop.join("applications.new");

    fs::rename(f.env.t2.join("app-office.meta"), f.root.join("office.meta")).unwrap();
    let e = vm::menu(&f.env, &h).unwrap_err();
    assert!(e.contains("T2 image metadata not found"), "{e}");
    assert!(snapshot(&apps(&f)) == before && !new.exists());
    fs::rename(f.root.join("office.meta"), f.env.t2.join("app-office.meta")).unwrap();

    // Not app_*: the generator stops inside its write loop, a partial set.
    // With a delta, or it is skipped before its name is seen (cu7 ruling 6).
    fs::write(f.env.t1_path("zz"), "class = \"app\"\ncid = 90\nmanifest = \"web\"\n").unwrap();
    fs::write(f.env.delta_path("zz"), b"").unwrap();
    let e = vm::menu(&f.env, &h).unwrap_err();
    assert!(e.contains("instance 'zz' does not begin with app_"), "{e}");
    assert!(snapshot(&apps(&f)) == before && !new.exists());
    fs::remove_file(f.env.t1_path("zz")).unwrap();
    fs::remove_file(f.env.delta_path("zz")).unwrap();

    let held = vm::launch_lock(&f.env).unwrap();
    assert!(vm::menu(&f.env, &h).unwrap_err().contains("has held"));
    drop(held);
    assert_eq!(snapshot(&apps(&f)), before);

    fs::remove_dir_all(apps(&f)).unwrap();
    fs::write(apps(&f), b"not a directory").unwrap();
    let e = vm::menu(&f.env, &h).unwrap_err();
    assert!(e.contains("is not a directory; not replaced"), "{e}");
    assert!(fs::read(apps(&f)).unwrap() == b"not a directory" && !new.exists());
    let j = journal_lines(&h);
    assert!(j.len() == 5 && j[1..].iter().all(|l| l.contains("): not updated: ")), "{j:?}");
}

#[test]
fn create_and_delete_rewrite_the_menu() {
    let f = Fixture::new();
    f.provisioned();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    assert_eq!(vm::create(&f.env, &h, &opts("app_m")).unwrap(), None);
    let names = listing(&apps(&f));
    for want in ["km-00-app_m-firefox-esr.desktop", "km-00-app_m-foot.desktop", "km-00-app_m-pcmanfm.desktop", "km-99-appvms.desktop"] {
        assert!(names.contains(&want.to_string()), "{want}: {names:?}");
    }
    assert_eq!(names.len(), 19);
    assert_eq!(vm::delete(&f.env, &h, "app_m", false).unwrap(), None);
    assert_eq!(listing(&apps(&f)).len(), 16);
    assert!(!listing(&apps(&f)).iter().any(|n| n.contains("app_m-")));

    // --reuse-home, then --purge.
    let mut o = opts("app_m");
    o.reuse_home = true;
    assert_eq!(vm::create(&f.env, &h, &o).unwrap(), None);
    assert_eq!(listing(&apps(&f)).len(), 19);
    let mut h2 = Fake::new();
    h2.lvs = h.lvs;
    h2.answers = answers(&["app_m"]);
    assert_eq!(vm::delete(&f.env, &h2, "app_m", true).unwrap(), None);
    assert_eq!(listing(&apps(&f)).len(), 16);
}

#[test]
fn refusals_and_provision_do_not_touch_the_menu() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::create(&f.env, &h, &opts("app_web")).unwrap_err();
    vm::delete(&f.env, &h, "app_none", false).unwrap_err();
    vm::delete(&f.env, &h, "app_none", true).unwrap_err();
    let mut u = Fake::new();
    u.fail_on = Some("mkfs.ext4".into());
    vm::create(&f.env, &u, &opts("app_u")).unwrap_err();
    vm::provision(&f.env, &h, "app_sandbox").unwrap();
    assert!(!h.called("katmate-generate-menu") && !u.called("katmate-generate-menu"));
    assert!(!f.env.desktop.exists());
}

#[test]
fn a_failed_menu_update_keeps_the_instance_and_the_live_set() {
    let f = Fixture::new();
    f.provisioned();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    let before = snapshot(&apps(&f));
    // app_work's layer meta gone: every generation fails, create's own layer is fine.
    fs::rename(f.env.t2.join("app-office.meta"), f.root.join("office.meta")).unwrap();

    let why = vm::create(&f.env, &h, &opts("app_m")).unwrap().expect("a menu failure");
    assert!(why.contains("T2 image metadata not found"), "{why}");
    assert!(f.env.t1_path("app_m").exists() && f.env.delta_path("app_m").exists() && h.lvs.borrow().contains("vg0/vm_app_m_home"));
    assert_eq!(snapshot(&apps(&f)), before);
    assert!(!f.env.desktop.join("applications.new").exists());
    let j = journal_lines(&h);
    assert!(j.last().unwrap().contains("create app_m (CID 32, ") && j.last().unwrap().contains("): created; menu not updated: katmate-generate-menu "), "{j:?}");

    let why = vm::delete(&f.env, &h, "app_m", false).unwrap().expect("a menu failure");
    assert!(why.contains("T2 image metadata not found"), "{why}");
    assert!(!f.env.t1_path("app_m").exists() && !f.env.delta_path("app_m").exists());
    assert_eq!(snapshot(&apps(&f)), before);
    let j = journal_lines(&h);
    assert!(j.last().unwrap().contains("): deleted; menu not updated: "), "{j:?}");

    fs::rename(f.root.join("office.meta"), f.env.t2.join("app-office.meta")).unwrap();
    vm::menu(&f.env, &h).unwrap();
    assert_eq!(snapshot(&apps(&f)), before);
}

#[test]
fn a_delete_failing_after_the_first_removal_rewrites_the_menu() {
    let f = Fixture::new();
    f.provisioned();
    let mut h = Fake::new();
    vm::create(&f.env, &h, &opts("app_p")).unwrap();
    assert_eq!(listing(&apps(&f)).len(), 19);
    h.fail_on = Some("lvremove".into());
    h.answers = answers(&["app_p"]);
    let e = vm::delete(&f.env, &h, "app_p", true).unwrap_err();
    assert!(e.contains("injected failure"), "{e}");
    assert!(!f.env.t1_path("app_p").exists());
    assert_eq!(listing(&apps(&f)).len(), 16);
    let j = journal_lines(&h);
    let last = j.last().unwrap();
    assert!(last.contains("): failed after the first removal: ") && !last.contains("menu not updated"), "{j:?}");
}

/// cu7 ruling 6: the installer's set before first boot, then a layer's
/// instance provisioned. An instance without its delta has no entries and one
/// generator journal line per run; one with a delta whose layer has no meta
/// still refuses the whole set.
#[test]
fn menu_skips_an_instance_without_a_delta() {
    let f = Fixture::new();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    assert_eq!(listing(&apps(&f)), vec!["km-99-appvms.desktop".to_string()]);
    let g = f.generator_journal();
    assert_eq!(g.len(), 5, "{g:?}");
    assert!(g[0].starts_with("-t katmate-generate-menu -- app_personal: no delta ") && g[0].ends_with("app_personal.qcow2, so not provisioned: no entries"), "{g:?}");
    assert!(journal_lines(&h).last().unwrap().contains("): updated: [katmate-generate-menu] 0 entries for 0 instances"));

    vm::provision(&f.env, &h, "app_sandbox").unwrap();
    vm::menu(&f.env, &h).unwrap();
    let names = listing(&apps(&f));
    assert_eq!(names, ["km-00-app_sandbox-firefox-esr.desktop", "km-00-app_sandbox-foot.desktop", "km-00-app_sandbox-pcmanfm.desktop", "km-99-appvms.desktop"]);
    assert!(journal_lines(&h).last().unwrap().contains("): updated: [katmate-generate-menu] 3 entries for 1 instances"));
    let g = f.generator_journal();
    let skipped: Vec<&str> = g[5..].iter().map(|l| l.split_whitespace().nth(3).unwrap()).collect();
    assert_eq!(skipped, ["app_personal:", "app_vault:", "app_web:", "app_work:"], "{g:?}");

    let before = snapshot(&apps(&f));
    fs::rename(f.env.t2.join("app-web.meta"), f.root.join("web.meta")).unwrap();
    let e = vm::menu(&f.env, &h).unwrap_err();
    assert!(e.contains("T2 image metadata not found"), "{e}");
    assert_eq!(snapshot(&apps(&f)), before);
}

/// While `menu` runs repeatedly, a reader looking the live path up never
/// finds it missing. Only the lookup is checked: a reader that opened the old
/// directory before a swap can see it emptied (cu5 report, § 5).
#[test]
fn the_live_path_is_never_missing_during_a_swap() {
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;
    let f = Fixture::new();
    let h = Fake::new();
    vm::menu(&f.env, &h).unwrap();
    let (stop, live) = (Arc::new(AtomicBool::new(false)), apps(&f));
    let reader = {
        let stop = stop.clone();
        std::thread::spawn(move || {
            let (mut looks, mut missing) = (0u64, 0u64);
            while !stop.load(Ordering::Relaxed) {
                looks += 1;
                if !fs::symlink_metadata(&live).map(|m| m.is_dir()).unwrap_or(false) {
                    missing += 1;
                }
            }
            (looks, missing)
        })
    };
    for _ in 0..30 {
        vm::menu(&f.env, &h).unwrap();
    }
    stop.store(true, Ordering::Relaxed);
    let (looks, missing) = reader.join().unwrap();
    assert!(looks > 1000 && missing == 0, "looks {looks}, missing {missing}");
}

// --- build (cu6) ----------------------------------------------------------------

const UNIT_CU6A: &str = "katmate-builder@cu6a.service";
const ID: &str = "0123456789abcdef0123456789abcdef";

impl Fixture {
    /// `systemctl is-active <unit>` answers the lines of units/<unit> in turn,
    /// the last one for good; no file is `inactive`.
    fn queue_systemctl(&self, unit: &str, states: &[&str]) {
        let units = self.root.join("units");
        exe(
            &self.root.join("bin/systemctl"),
            &format!(
                "#!/bin/sh\nq='{}'/\"$2\"\n[ -f \"$q\" ] || {{ echo inactive; exit 3; }}\nfirst=$(head -n1 \"$q\")\n\
                 if [ \"$(wc -l <\"$q\")\" -gt 1 ]; then tail -n +2 \"$q\" >\"$q.new\" && mv \"$q.new\" \"$q\"; fi\necho \"$first\"\n",
                units.display()
            ),
        );
        fs::write(units.join(unit), states.iter().map(|s| format!("{s}\n")).collect::<String>()).unwrap();
    }

    /// What the unit's preparation and finish leave: the per-run record and,
    /// if given, the result. Answers the log directory.
    fn builder_run(&self, layer: &str, id: &str, result: Option<&str>) -> PathBuf {
        let log = self.env.builder_log.join(layer).join("20261128T120000Z");
        fs::create_dir_all(&log).unwrap();
        let st = self.env.run_dir.join("builder").join(layer);
        fs::create_dir_all(&st).unwrap();
        fs::write(st.join("state"), format!("INVOCATION_ID={id}\nLOG_DIR={}\nHELD=builder_{layer} 206\n", log.display())).unwrap();
        if let Some(r) = result {
            fs::write(log.join("result"), r).unwrap();
        }
        log
    }
}

fn cu6a_host() -> Fake {
    Fake { check_image: Ok("[katmate-check-image] layer 'cu6a' OK\nAPP_LV=vg0/vm_app_cu6a\n".into()), ..Fake::new() }
}

#[test]
fn build_refused_by_the_check_starts_nothing() {
    let f = Fixture::new();
    let h = Fake {
        prepare_check: Err("katmate-builder-prepare --check web exited 1: [katmate-builder-prepare] FATAL: vg0/vm_app_web exists already. Rebuilding a layer is open problem #71.".into()),
        ..Fake::new()
    };
    let e = build::build(&f.env, &h, "web").unwrap_err();
    assert!(e.starts_with("build web: refused: ") && e.contains("open problem #71"), "{e}");
    assert_eq!(h.calls().len(), 2, "{:?}", h.calls());
    assert_eq!(h.calls()[0], "katmate-builder-prepare --check web");
    assert!(h.calls()[1].starts_with("logger -t katmate-vm -- build web: refused: "), "{:?}", h.calls());
    assert!(!h.called("systemctl"));
}

#[test]
fn build_refused_while_its_unit_runs() {
    let f = Fixture::new();
    for st in ["activating", "active", "deactivating"] {
        f.queue_systemctl(UNIT_CU6A, &[st]);
        let h = cu6a_host();
        let e = build::build(&f.env, &h, "cu6a").unwrap_err();
        assert!(e.contains(&format!("refused: {UNIT_CU6A} is {st}")) && e.contains("journalctl -fu"), "{e}");
        assert!(!h.called("systemctl"), "{:?}", h.calls());
    }
}

#[test]
fn build_ok_needs_the_result_and_both_layer_checks() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "active", "deactivating", "inactive"]);
    let log = f.builder_run("cu6a", ID, Some("OK\n"));
    let h = cu6a_host();
    let line = build::build(&f.env, &h, "cu6a").unwrap();
    let meta = f.env.t2.join("app-cu6a.meta");
    assert!(line.starts_with(&format!("build cu6a: OK, vg0/vm_app_cu6a frozen, meta {}, ", meta.display())), "{line}");
    assert!(line.ends_with(&format!("; log {}", log.display())), "{line}");
    let calls: Vec<String> = h.calls().into_iter().filter(|c| !c.starts_with("logger")).collect();
    assert_eq!(
        calls,
        [
            "katmate-builder-prepare --check cu6a".to_string(),
            format!("systemctl start {UNIT_CU6A}"),
            format!("systemctl show -p InvocationID --value {UNIT_CU6A}"),
            "katmate-check-image --layer cu6a".to_string(),
            "katmate-activate-lvs --layer cu6a".to_string(),
        ]
    );
    assert!(h.calls().last().unwrap().starts_with("logger -t katmate-vm -- build cu6a: OK"), "{:?}", h.calls());
}

#[test]
fn build_ok_with_warnings_says_so() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
    f.builder_run("cu6a", ID, Some("OK\nWARNING NETCFG REMOVE 206 to CID 3 failed: timeout\n"));
    let line = build::build(&f.env, &cu6a_host(), "cu6a").unwrap();
    assert!(line.contains("; warnings: NETCFG REMOVE 206 to CID 3 failed: timeout; log "), "{line}");
}

#[test]
fn build_ok_result_is_not_enough_when_a_layer_check_refuses() {
    let f = Fixture::new();
    for (fail_on, what) in [("katmate-check-image", "the layer check refused"), ("katmate-activate-lvs", "not active and frozen")] {
        f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
        f.builder_run("cu6a", ID, Some("OK\n"));
        let h = Fake {
            check_image: if fail_on == "katmate-check-image" { Err("katmate-check-image --layer cu6a exited 1: no meta".into()) } else { cu6a_host().check_image },
            fail_on: (fail_on == "katmate-activate-lvs").then(|| "katmate-activate-lvs".to_string()),
            ..Fake::new()
        };
        let e = build::build(&f.env, &h, "cu6a").unwrap_err();
        assert!(e.starts_with("build cu6a: FAILED: the build reported OK, but ") && e.contains(what), "{e}");
    }
}

#[test]
fn build_failed_result_is_the_outcome() {
    let f = Fixture::new();
    f.queue_systemctl("katmate-builder@cu6b.service", &["inactive", "active", "failed"]);
    let log = f.builder_run("cu6b", ID, Some("FAIL the console reports KMB-RESULT FAIL apt-install 100\n"));
    let h = cu6a_host();
    let e = build::build(&f.env, &h, "cu6b").unwrap_err();
    assert_eq!(e, format!("build cu6b: FAILED: the console reports KMB-RESULT FAIL apt-install 100; log {}", log.display()));
    assert!(!h.called("katmate-check-image") && !h.called("katmate-activate-lvs"));
}

/// C5's second build: the unit's start fails at the preparation's hold, and
/// the outcome is the finish's record of that refusal.
#[test]
fn build_refused_at_preparation_reports_the_recorded_reason() {
    let f = Fixture::new();
    f.queue_systemctl("katmate-builder@cu6e.service", &["inactive", "deactivating", "failed"]);
    let reason = "refused at preparation: slot 06 of netvm not held for builder_cu6e: slot 06 is held by builder_cu6d with LINK_ID 206; not held for builder_cu6e. One build runs at a time.";
    let log = f.builder_run("cu6e", ID, Some(&format!("FAIL {reason}\n")));
    let h = Fake { start: Err("systemctl start katmate-builder@cu6e.service exited 1: Job for katmate-builder@cu6e.service failed".into()), ..Fake::new() };
    let e = build::build(&f.env, &h, "cu6e").unwrap_err();
    assert_eq!(e, format!("build cu6e: FAILED: {reason}; log {}", log.display()));
}

#[test]
fn build_refused_before_any_record_names_the_journal() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "failed"]);
    let h = Fake { start: Err("systemctl start katmate-builder@cu6a.service exited 1: Job failed".into()), ..Fake::new() };
    let e = build::build(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.starts_with("build cu6a: FAILED before the build was recorded: systemctl start") && e.ends_with(&format!("see journalctl -u {UNIT_CU6A}")), "{e}");
}

#[test]
fn build_refuses_a_record_of_another_invocation() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
    f.builder_run("cu6a", "ffffffffffffffffffffffffffffffff", Some("OK\n"));
    let h = cu6a_host();
    let e = build::build(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.contains("names invocation 'ffffffffffffffffffffffffffffffff', the unit's is '0123456789abcdef0123456789abcdef'"), "{e}");
    assert!(!h.called("katmate-check-image"));
}

#[test]
fn build_refuses_a_log_directory_outside_its_root() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
    f.builder_run("cu6a", ID, Some("OK\n"));
    let st = f.env.run_dir.join("builder/cu6a/state");
    fs::write(&st, format!("INVOCATION_ID={ID}\nLOG_DIR=/tmp/elsewhere\n")).unwrap();
    let e = build::build(&f.env, &cu6a_host(), "cu6a").unwrap_err();
    assert!(e.contains("names the log directory '/tmp/elsewhere', not one under"), "{e}");
}

#[test]
fn build_without_a_result_is_a_failure() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
    let log = f.builder_run("cu6a", ID, None);
    let e = build::build(&f.env, &cu6a_host(), "cu6a").unwrap_err();
    assert_eq!(e, format!("build cu6a: FAILED: {} was not written, so the finish did not complete; log {}", log.join("result").display(), log.display()));
}

/// Ruling on the plan: an interrupt does not stop the build; the command
/// says where it runs and how to follow and stop it.
#[test]
fn build_interrupted_leaves_the_unit_running() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active"]);
    let log = f.builder_run("cu6a", ID, None);
    f.env.interrupted.store(true, Ordering::SeqCst);
    let h = cu6a_host();
    let e = build::build(&f.env, &h, "cu6a").unwrap_err();
    assert_eq!(
        e,
        format!(
            "build cu6a: interrupted; the build goes on in {UNIT_CU6A}: follow it with 'journalctl -fu {UNIT_CU6A}', stop it with 'systemctl stop {UNIT_CU6A}' (its cleanup runs either way); log {}",
            log.display()
        )
    );
    assert!(!h.called("systemctl stop"), "{:?}", h.calls());
}

#[test]
fn build_gives_up_on_an_unreadable_unit_state() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "garbage"]);
    f.builder_run("cu6a", ID, None);
    let e = build::build(&f.env, &cu6a_host(), "cu6a").unwrap_err();
    assert!(e.contains("systemctl is-active answers 'garbage'"), "{e}");
}

// --- renew (ADR-045) -------------------------------------------------------------

fn renew_tmp(f: &Fixture, name: &str) -> PathBuf {
    PathBuf::from(format!("{}{}", f.env.delta_path(name).display(), vm::RENEW_SUFFIX))
}

fn journal_only(h: &Fake) -> Vec<String> {
    h.calls().into_iter().filter(|c| c.starts_with("logger")).collect()
}

/// No LV, home, mount, T1 or menu operation: what renew must never do.
fn renew_touched_nothing_else(h: &Fake) {
    for p in ["lvcreate", "lvremove", "lvchange", "mkfs", "mount", "umount", "install", "katmate-generate-menu"] {
        assert!(!h.called(p), "{p} was called: {:?}", h.calls());
    }
}

#[test]
fn renew_replaces_the_delta_over_the_new_generation() {
    let f = Fixture::new();
    let h = Fake { check_image: Ok("[katmate-check-image] layer 'web' OK\nAPP_LV=vg0/vm_app_web.b\n".into()), ..Fake::new() };
    let delta = f.env.delta_path("app_web");
    fs::write(&delta, b"old delta").unwrap();
    let t1p = f.env.t1_path("app_web");
    let t1_before = fs::read(&t1p).unwrap();
    vm::renew(&f.env, &h, "app_web").unwrap();
    assert_eq!(fs::read(&delta).unwrap(), b"QFI\xfb");
    assert_eq!(mode(&delta), 0o644);
    assert!(!renew_tmp(&f, "app_web").exists());
    assert_eq!(fs::read(&t1p).unwrap(), t1_before);
    let d = delta.display();
    let tmp = renew_tmp(&f, "app_web");
    let order: Vec<String> = h.calls().into_iter().filter(|c| c.starts_with("qemu-img") || c.starts_with("katmate-")).filter(|c| !c.starts_with("katmate-t1-read")).collect();
    assert_eq!(
        order,
        [
            format!("qemu-img info -f qcow2 {d}"),
            "katmate-check-image --layer web".to_string(),
            "katmate-activate-lvs --layer web".to_string(),
            format!("qemu-img create -q -f qcow2 -F raw -b /dev/vg0/vm_app_web.b {} 10G", tmp.display()),
        ]
    );
    renew_touched_nothing_else(&h);
    let by = std::env::var("SUDO_USER").unwrap_or_else(|_| "<no SUDO_USER>".into());
    assert_eq!(
        journal_only(&h),
        [format!("logger -t katmate-vm -- renew app_web (CID 21, invoked by {by}): renewed: {d} over /dev/vg0/vm_app_web.b; the old delta was over /dev/vg0/vm_app_web")]
    );
}

#[test]
fn renew_of_a_current_delta_is_a_clean_root() {
    let f = Fixture::new();
    let h = Fake::new();
    fs::write(f.env.delta_path("app_web"), b"old delta").unwrap();
    vm::renew(&f.env, &h, "app_web").unwrap();
    assert_eq!(fs::read(f.env.delta_path("app_web")).unwrap(), b"QFI\xfb");
    let j = journal_only(&h);
    assert!(j.len() == 1 && j[0].ends_with("the old delta was over /dev/vg0/vm_app_web already, the current generation: renewed anyway, a clean root"), "{j:?}");
    renew_touched_nothing_else(&h);
}

#[test]
fn renew_of_a_home_without_a_delta_makes_one() {
    let f = Fixture::new();
    let h = Fake::new();
    assert!(!f.env.delta_path("app_web").exists());
    vm::renew(&f.env, &h, "app_web").unwrap();
    assert_eq!(fs::read(f.env.delta_path("app_web")).unwrap(), b"QFI\xfb");
    assert!(!h.called("qemu-img info"), "{:?}", h.calls());
    let j = journal_only(&h);
    assert!(j.len() == 1 && j[0].ends_with("over /dev/vg0/vm_app_web; it had no delta"), "{j:?}");
    renew_touched_nothing_else(&h);
}

#[test]
fn renew_refusals_change_nothing() {
    let f = Fixture::new();
    let delta = f.env.delta_path("app_web");
    // e(name, host): refused, nothing made, the delta as it was, one journal line.
    let e = |name: &str, h: &Fake| {
        let before = fs::read(&delta).ok();
        let e = vm::renew(&f.env, h, name).unwrap_err();
        assert!(!h.called("qemu-img create"), "{e}: {:?}", h.calls());
        assert_eq!(fs::read(&delta).ok(), before, "{e}");
        renew_touched_nothing_else(h);
        let j = journal_only(h);
        assert!(j.len() == 1 && j[0].contains(&format!("renew {name} (CID ")) && j[0].contains("): refused: "), "{j:?}");
        e
    };
    fs::write(&delta, b"old delta").unwrap();
    assert!(e("netvm", &Fake::new()).contains("does not begin with app_"));
    assert!(e("app_none", &Fake::new()).contains("no T1 file"));
    fs::write(f.env.t1_path("app_sys"), "class = \"sys\"\ncid = 9\n").unwrap();
    assert!(e("app_sys", &Fake::new()).contains("class = 'sys'"));
    fs::remove_file(f.env.t1_path("app_sys")).unwrap();
    fs::write(f.env.t1_path("app_eph"), "class = \"app\"\ncid = 40\nmanifest = \"web\"\npersistence = \"ephemeral\"\n").unwrap();
    assert!(e("app_eph", &Fake::new()).contains("persistence = 'ephemeral'"));
    fs::remove_file(f.env.t1_path("app_eph")).unwrap();
    fs::create_dir(f.env.d_path("app_web")).unwrap();
    assert!(e("app_web", &Fake::new()).contains("app_web.d exists"));
    fs::remove_dir(f.env.d_path("app_web")).unwrap();
    for (unit, st) in [("katmate-app-routed@app_web.service", "active"), ("katmate-app-offline@app_web.service", "activating")] {
        f.unit(unit, st);
        let m = e("app_web", &Fake::new());
        assert!(m.contains(&format!("{unit} is '{st}'; stop it first: katmate-launch --stop app_web")), "{m}");
        fs::remove_file(f.root.join("units").join(unit)).unwrap();
    }
    f.owner("netvm", "01", "app_web", 201);
    assert!(e("app_web", &Fake::new()).contains("app_web holds slot 01 of netVM 'netvm' (LINK_ID 201)"));
    fs::remove_dir_all(f.env.run_dir.join("link")).unwrap();
    let tmp = renew_tmp(&f, "app_web");
    fs::write(&tmp, b"left over").unwrap();
    let m = e("app_web", &Fake::new());
    assert!(m.contains(&format!("{} exists: the leftover of an interrupted renew", tmp.display())), "{m}");
    assert_eq!(fs::read(&tmp).unwrap(), b"left over");
    fs::remove_file(&tmp).unwrap();
    let locked = Fake {
        info: Err("qemu-img info -f qcow2 x exited 1: qemu-img: Could not open 'x': Failed to get shared \"write\" lock".into()),
        ..Fake::new()
    };
    let m = e("app_web", &locked);
    assert!(m.contains("cannot be read under qemu's shared lock") && m.contains("write\" lock") && m.contains("stop it first"), "{m}");
    let h = Fake::new();
    h.lvs.borrow_mut().remove("vg0/vm_app_web_home");
    assert!(e("app_web", &h).contains("a delta without a home is not renewed"));
    let h = Fake::new();
    h.lvs.borrow_mut().remove("vg0/vm_app_web_home");
    h.lvs.borrow_mut().insert("vg1/vm_app_web_home".into());
    assert!(e("app_web", &h).contains("vg1/vm_app_web_home is not in the layer's volume group vg0"));
    let stale = Fake { check_image: Err("katmate-check-image --layer web exited 1: [katmate-check-image] FATAL: layer 'web' is stale".into()), ..Fake::new() };
    assert!(e("app_web", &stale).contains("layer 'web' refused"));
    fs::remove_file(&delta).unwrap();
    std::os::unix::fs::symlink(f.root.join("elsewhere.qcow2"), &delta).unwrap();
    assert!(e("app_web", &Fake::new()).contains("is not a regular file"));
    fs::remove_file(&delta).unwrap();
    // A delta without a home, and no delta: the first is the refusal above,
    // the second needs the home too.
    let h = Fake::new();
    h.lvs.borrow_mut().remove("vg0/vm_app_web_home");
    assert!(e("app_web", &h).contains("there is no home LV vm_app_web_home"));
}

#[test]
fn renew_undoes_its_temporary_delta_and_keeps_the_old_one() {
    let f = Fixture::new();
    let h = Fake { fail_on: Some("qemu-img create".into()), check_image: Ok("[katmate-check-image] layer 'web' OK\nAPP_LV=vg0/vm_app_web.b\n".into()), ..Fake::new() };
    let delta = f.env.delta_path("app_web");
    fs::write(&delta, b"old delta").unwrap();
    let e = vm::renew(&f.env, &h, "app_web").unwrap_err();
    assert!(e.contains("Undone, in reverse") && e.contains(&format!("{} is as it was", delta.display())), "{e}");
    assert_eq!(fs::read(&delta).unwrap(), b"old delta");
    assert!(!renew_tmp(&f, "app_web").exists());
    let j = journal_only(&h);
    assert!(j.len() == 1 && j[0].contains("): undone: "), "{j:?}");
    renew_touched_nothing_else(&h);
}

#[test]
fn renew_waits_for_the_launch_lock() {
    let f = Fixture::new();
    let _held = vm::launch_lock(&f.env).unwrap();
    let h = Fake::new();
    let e = vm::renew(&f.env, &h, "app_web").unwrap_err();
    assert!(e.contains("has held") && e.contains("launch/lock"), "{e}");
    assert!(!h.called("qemu-img"));
}

// --- build --rebuild (ADR-045) ---------------------------------------------------

const CU6A_B: &str = "vg0/vm_app_cu6a.b";

fn rebuild_host(target: &str) -> Fake {
    Fake {
        prepare_check: Ok(format!("[katmate-builder-prepare] layer 'cu6a': may be rebuilt into {target}\nTARGET={target}\n")),
        check_image: Ok(format!("[katmate-check-image] layer 'cu6a' OK\nAPP_LV={target}\n")),
        lv_attr: "  Vri---tz-k\n".into(),
        ..Fake::new()
    }
}

#[test]
fn rebuild_removes_the_other_generation_then_builds_into_it() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "active", "inactive"]);
    let log = f.builder_run("cu6a", ID, Some("OK\n"));
    let h = rebuild_host(CU6A_B);
    h.lvs.borrow_mut().insert(CU6A_B.into());
    let (line, menu) = build::rebuild(&f.env, &h, "cu6a").unwrap();
    assert!(menu.is_none());
    assert!(line.starts_with(&format!("build --rebuild cu6a: OK, {CU6A_B} frozen, meta ")), "{line}");
    assert!(
        line.contains(&format!("; log {}", log.display())) && line.contains("is refused at start until 'katmate-vm renew <name>'; menu updated: "),
        "{line}"
    );
    assert!(!h.lvs.borrow().contains(CU6A_B));
    // The entries are rewritten last, after both layer checks.
    assert!(h.calls().iter().rfind(|c| !c.starts_with("logger")).unwrap().starts_with("katmate-generate-menu "), "{:?}", h.calls());
    assert!(f.env.desktop.join("applications").is_dir());
    let calls: Vec<String> = h.calls().into_iter().filter(|c| !c.starts_with("logger") && !c.starts_with("katmate-generate-menu")).collect();
    assert_eq!(
        calls,
        [
            "katmate-builder-prepare --check --rebuild cu6a".to_string(),
            "lvs --noheadings --separator / -o vg_name,lv_name".to_string(),
            format!("lvs --noheadings -o lv_attr {CU6A_B}"),
            format!("lvchange -an {CU6A_B}"),
            format!("lvremove -q -y {CU6A_B}"),
            format!("systemctl start {UNIT_CU6A}"),
            format!("systemctl show -p InvocationID --value {UNIT_CU6A}"),
            "katmate-check-image --layer cu6a".to_string(),
            "katmate-activate-lvs --layer cu6a".to_string(),
        ]
    );
    let j = journal_only(&h);
    assert!(j.len() == 2 && j[0].contains(&format!("build --rebuild cu6a: removed {CU6A_B}, the generation the meta does not name")), "{j:?}");
}

#[test]
fn rebuild_with_the_target_absent_removes_nothing() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "inactive"]);
    f.builder_run("cu6a", ID, Some("OK\n"));
    let h = rebuild_host("vg0/vm_app_cu6a");
    build::rebuild(&f.env, &h, "cu6a").unwrap();
    assert!(!h.called("lvchange") && !h.called("lvremove") && !h.called("lvs --noheadings -o lv_attr"), "{:?}", h.calls());
}

#[test]
fn rebuild_refusals_remove_and_start_nothing() {
    let f = Fixture::new();
    let nothing = |h: &Fake| {
        for p in ["lvchange", "lvremove", "systemctl start", "katmate-generate-menu"] {
            assert!(!h.called(p), "{p}: {:?}", h.calls());
        }
        assert!(h.lvs.borrow().contains(CU6A_B));
    };
    // R5: the check refuses while a delta backs onto the target.
    let h = Fake {
        prepare_check: Err(format!(
            "katmate-builder-prepare --check --rebuild cu6a exited 1: [katmate-builder-prepare] FATAL: a delta backs onto /dev/{CU6A_B}, so layer 'cu6a' is not built into it: app_l71t. Renew each with: katmate-vm renew <name>"
        )),
        ..rebuild_host(CU6A_B)
    };
    h.lvs.borrow_mut().insert(CU6A_B.into());
    let e = build::rebuild(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.starts_with("build --rebuild cu6a: refused: ") && e.contains("app_l71t") && e.contains("katmate-vm renew"), "{e}");
    assert_eq!(h.calls()[0], "katmate-builder-prepare --check --rebuild cu6a");
    nothing(&h);
    // Open.
    let h = Fake { lv_attr: "  Vri-aotz-k\n".into(), ..rebuild_host(CU6A_B) };
    h.lvs.borrow_mut().insert(CU6A_B.into());
    let e = build::rebuild(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.contains(&format!("{CU6A_B}, the generation the meta does not name, has lv_attr 'Vri-aotz-k'")) && e.contains("Nothing was removed"), "{e}");
    nothing(&h);
    // A target that is not one of the layer's generations.
    for t in ["vg0/vm_app_gw_w2", "vg0/vm_app_cu6a.c", "vg0/vm_app_cu6", "-x/vm_app_cu6a"] {
        let h = rebuild_host(t);
        h.lvs.borrow_mut().insert(CU6A_B.into());
        let e = build::rebuild(&f.env, &h, "cu6a").unwrap_err();
        assert!(e.contains(&format!("named TARGET={t}, which is not a generation of layer 'cu6a'")), "{e}");
        nothing(&h);
    }
    // No TARGET line.
    let h = Fake { prepare_check: Ok("[katmate-builder-prepare] may be rebuilt\n".into()), ..rebuild_host(CU6A_B) };
    h.lvs.borrow_mut().insert(CU6A_B.into());
    assert!(build::rebuild(&f.env, &h, "cu6a").unwrap_err().contains("named no TARGET"));
    nothing(&h);
    // Its unit runs: checked before anything is removed.
    f.queue_systemctl(UNIT_CU6A, &["active"]);
    let h = rebuild_host(CU6A_B);
    h.lvs.borrow_mut().insert(CU6A_B.into());
    assert!(build::rebuild(&f.env, &h, "cu6a").unwrap_err().contains(&format!("refused: {UNIT_CU6A} is active")));
    nothing(&h);
}

/// Ruling 4 removes the other generation before the build; a build that then
/// fails does not bring it back. The meta and the generation it names are
/// not touched by katmate-vm at all.
#[test]
fn a_failed_rebuild_after_the_removal_is_reported_as_failed() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "inactive"]);
    f.builder_run("cu6a", ID, Some("FAIL the console reports KMB-RESULT FAIL apt-update 1\n"));
    let h = rebuild_host(CU6A_B);
    h.lvs.borrow_mut().insert(CU6A_B.into());
    let e = build::rebuild(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.starts_with("build --rebuild cu6a: FAILED: the console reports KMB-RESULT FAIL apt-update 1"), "{e}");
    assert!(h.called(&format!("lvremove -q -y {CU6A_B}")));
    assert!(!h.called("katmate-check-image") && !h.called("katmate-activate-lvs") && !h.called("katmate-generate-menu"));
}

#[test]
fn a_rebuild_whose_menu_update_fails_is_rebuilt_and_says_so() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "inactive"]);
    f.builder_run("cu6a", ID, Some("OK\n"));
    fs::write(&f.env.desktop, b"not a directory").unwrap();
    let h = rebuild_host(CU6A_B);
    let (line, menu) = build::rebuild(&f.env, &h, "cu6a").unwrap();
    let why = menu.expect("the menu failure is returned");
    assert!(why.contains(&format!("cannot create {}", f.env.desktop.display())), "{why}");
    assert!(line.starts_with(&format!("build --rebuild cu6a: OK, {CU6A_B} frozen")) && line.ends_with(&format!("; menu not updated: {why}")), "{line}");
    let j = journal_only(&h);
    assert!(j.len() == 1 && j[0].contains("; menu not updated: "), "{j:?}");
}

#[test]
fn a_rebuild_waits_for_the_launch_lock_before_the_menu() {
    let f = Fixture::new();
    f.queue_systemctl(UNIT_CU6A, &["inactive", "inactive"]);
    f.builder_run("cu6a", ID, Some("OK\n"));
    let _held = vm::launch_lock(&f.env).unwrap();
    let h = rebuild_host(CU6A_B);
    let (line, menu) = build::rebuild(&f.env, &h, "cu6a").unwrap();
    assert!(menu.is_some_and(|e| e.contains("has held")), "{line}");
    assert!(!h.called("katmate-generate-menu"));
}

#[test]
fn plain_build_checks_without_rebuild() {
    let f = Fixture::new();
    let h = Fake {
        prepare_check: Err("katmate-builder-prepare --check cu6a exited 1: [katmate-builder-prepare] FATAL: layer 'cu6a' has a meta already: /var/lib/katmate/app-cu6a.meta. Rebuild it with: katmate-vm build --rebuild cu6a".into()),
        ..Fake::new()
    };
    let e = build::build(&f.env, &h, "cu6a").unwrap_err();
    assert!(e.starts_with("build cu6a: refused: ") && e.contains("katmate-vm build --rebuild cu6a"), "{e}");
    assert_eq!(h.calls()[0], "katmate-builder-prepare --check cu6a");
    assert!(!h.called("lvs") && !h.called("systemctl"));
}
