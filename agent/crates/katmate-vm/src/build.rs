//! `build <layer>` (cu6; ADR-043 §1, §3): a layer from its manifest, through
//! `katmate-builder@<layer>.service`, which owns QEMU and the cleanup. This
//! command checks, starts the unit, blocks until it ends, and reads the
//! outcome: exit 0 only when the layer is frozen and its meta written.
//!
//! The refusals before the start are `katmate-builder-prepare --check`'s, the
//! same function the unit's preparation runs (one manifest parser: R150's
//! rule, as `katmate-t1-read`), so a refused request leaves no unit record.
//! One build at a time is the preparation's slot-06 hold, not a check here.

use crate::host::Host;
use crate::vm::{log, logger, parse_app_lv, Env, Result};
use katmate_alloc::unit_state;
use std::fs;
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

/// Set by SIGINT, SIGTERM and SIGHUP while `build` waits (`main` installs
/// the handler): the build goes on, this command stops waiting.
pub static INTERRUPTED: AtomicBool = AtomicBool::new(false);

extern "C" fn on_signal(_: libc::c_int) {
    INTERRUPTED.store(true, Ordering::SeqCst);
}

pub fn install_interrupt_handler() -> Result<()> {
    for s in [libc::SIGINT, libc::SIGTERM, libc::SIGHUP] {
        // SAFETY: the handler only stores to an atomic.
        if unsafe { libc::signal(s, on_signal as *const () as libc::sighandler_t) } == libc::SIG_ERR {
            return Err(format!("cannot install a handler for signal {s}: {}", io::Error::last_os_error()));
        }
    }
    Ok(())
}

pub fn unit(layer: &str) -> String {
    format!("katmate-builder@{layer}.service")
}

fn how_to(layer: &str) -> String {
    let u = unit(layer);
    format!("follow it with 'journalctl -fu {u}', stop it with 'systemctl stop {u}' (its cleanup runs either way)")
}

/// `KEY=value` lines; the first match, as `km_meta_get`.
fn kv<'a>(text: &'a str, key: &str) -> Option<&'a str> {
    text.lines().find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
}

fn read(p: &Path) -> Result<Option<String>> {
    match fs::read_to_string(p) {
        Ok(t) => Ok(Some(t)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("cannot read {}: {e}", p.display())),
    }
}

/// The unit's journal is the place to look when no build log can be named.
fn journal_hint(layer: &str) -> String {
    format!("journalctl -u {}", unit(layer))
}

/// `Ok(line)`: built, and the outcome line is printed. `Err`: refused, failed
/// or interrupted; the message is the outcome line, for the caller's FATAL.
/// Either way one journal line, tag `katmate-vm`.
pub fn build(env: &Env, host: &dyn Host, layer: &str) -> Result<String> {
    let t0 = Instant::now();
    let r = build_inner(env, host, layer, t0);
    let line = match &r {
        Ok(l) => {
            log(l);
            l.clone()
        }
        Err(l) => l.clone(),
    };
    logger(env, host, &format!("{line} (invoked by {})", crate::vm::invoked_by()));
    r
}

fn build_inner(env: &Env, host: &dyn Host, layer: &str, t0: Instant) -> Result<String> {
    host.run(&[&env.lib("katmate-builder-prepare"), "--check", layer]).map_err(|e| format!("build {layer}: refused: {e}"))?;
    let u = unit(layer);
    let st = unit_state(&env.systemctl(), &u).map_err(|e| e.0)?;
    if matches!(st.as_str(), "active" | "activating" | "deactivating" | "reloading") {
        return Err(format!("build {layer}: refused: {u} is {st}; {}", how_to(layer)));
    }

    log(format!("build {layer}: starting {u}; {}", how_to(layer)));
    let started = host.run(&[&env.bin("systemctl"), "start", &u]);
    if let Err(e) = &started {
        log(format!("build {layer}: systemctl start {u} failed: {e}"));
    }
    let id = host
        .run(&[&env.bin("systemctl"), "show", "-p", "InvocationID", "--value", &u])
        .map(|s| s.trim().to_string())
        .unwrap_or_default();

    let state_path = env.run_dir.join("builder").join(layer).join("state");
    let log_dir = match read(&state_path)? {
        Some(rec) if !id.is_empty() && kv(&rec, "INVOCATION_ID") == Some(id.as_str()) => {
            let d = kv(&rec, "LOG_DIR").unwrap_or_default().to_string();
            let root = env.builder_log.join(layer);
            if !Path::new(&d).starts_with(&root) || Path::new(&d) == root {
                return Err(format!("build {layer}: {} names the log directory '{d}', not one under {}", state_path.display(), root.display()));
            }
            Some(d)
        }
        Some(rec) if started.is_ok() => {
            return Err(format!(
                "build {layer}: {} names invocation '{}', the unit's is '{id}'; the outcome cannot be attributed. See {}",
                state_path.display(),
                kv(&rec, "INVOCATION_ID").unwrap_or("<none>"),
                journal_hint(layer)
            ))
        }
        _ => None,
    };
    if let Some(d) = &log_dir {
        log(format!("build {layer}: log {d}"));
    }
    let where_ = || log_dir.as_ref().map_or_else(|| format!("see {}", journal_hint(layer)), |d| format!("log {d}"));

    let mut odd = 0;
    loop {
        if env.interrupted.load(Ordering::SeqCst) {
            return Err(format!("build {layer}: interrupted; the build goes on in {u}: {}; {}", how_to(layer), where_()));
        }
        let st = unit_state(&env.systemctl(), &u).map_err(|e| e.0)?;
        match st.as_str() {
            "active" | "activating" | "deactivating" | "reloading" => odd = 0,
            "inactive" | "failed" => break,
            other => {
                odd += 1;
                if odd >= 5 {
                    return Err(format!("build {layer}: systemctl is-active answers '{other}' for {u}; {}", where_()));
                }
            }
        }
        std::thread::sleep(env.poll);
    }
    let secs = t0.elapsed().as_secs();

    let Some(d) = log_dir else {
        let why = started.err().unwrap_or_else(|| "the unit ended without a record of its run".to_string());
        return Err(format!("build {layer}: FAILED before the build was recorded: {why}; see {}", journal_hint(layer)));
    };
    let result_path = Path::new(&d).join("result");
    let Some(result) = read(&result_path)? else {
        return Err(format!("build {layer}: FAILED: {} was not written, so the finish did not complete; log {d}", result_path.display()));
    };
    let mut lines = result.lines();
    let first = lines.next().unwrap_or_default();
    let warnings: Vec<&str> = lines.filter_map(|l| l.strip_prefix("WARNING ")).collect();
    let warned = if warnings.is_empty() { String::new() } else { format!("; warnings: {}", warnings.join("; ")) };
    if first != "OK" {
        let why = first.strip_prefix("FAIL ").unwrap_or(first);
        return Err(format!("build {layer}: FAILED: {why}{warned}; log {d}"));
    }

    // Frozen and with a meta, by the functions that gate an instance's start
    // (ADR-043's note of 2026-10-20).
    let out = host
        .run(&[&env.lib("katmate-check-image"), "--layer", layer])
        .map_err(|e| format!("build {layer}: FAILED: the build reported OK, but the layer check refused: {e}{warned}; log {d}"))?;
    let (vg, lv) = parse_app_lv(&out).map_err(|e| format!("build {layer}: FAILED: {e}; log {d}"))?;
    host.run(&[&env.lib("katmate-activate-lvs"), "--layer", layer])
        .map_err(|e| format!("build {layer}: FAILED: the build reported OK, but the layer is not active and frozen: {e}{warned}; log {d}"))?;
    let meta = env.t2.join(format!("app-{layer}.meta"));
    Ok(format!("build {layer}: OK, {vg}/{lv} frozen, meta {}, {secs} s{warned}; log {d}", meta.display()))
}
