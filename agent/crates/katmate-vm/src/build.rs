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
use crate::vm::{journal, launch_lock, list_lvs, log, logger, lvm_name_ok, menu_update, parse_app_lv, Env, Result};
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
/// Either way one journal line, tag `katmate-vm`. A layer that has a meta is
/// refused by the check, which names `--rebuild`.
pub fn build(env: &Env, host: &dyn Host, layer: &str) -> Result<String> {
    run(env, host, layer, false).map(|(line, _)| line)
}

/// `build --rebuild <layer>` (ADR-045): into the generation the layer's meta
/// does not name. An LV of that name is removed first if nothing has it open;
/// the check has already refused if a delta backs onto it. A build that fails
/// after that removal leaves the meta and the named generation as they were.
/// After a successful rebuild the launcher's entries are rewritten under the
/// launch lock, as `katmate-vm menu` does, because the new meta's RUN may
/// differ. `Ok((line, Some(reason)))`: rebuilt, entries not updated (exit 3).
pub fn rebuild(env: &Env, host: &dyn Host, layer: &str) -> Result<(String, Option<String>)> {
    run(env, host, layer, true)
}

fn run(env: &Env, host: &dyn Host, layer: &str, rebuild: bool) -> Result<(String, Option<String>)> {
    let t0 = Instant::now();
    let r = build_inner(env, host, layer, rebuild, t0);
    let mut menu = None;
    let line = match &r {
        Ok(l) if rebuild => match launch_lock(env).and_then(|_lock| menu_update(env, host)) {
            Ok(summary) => format!("{l}; menu updated: {summary}"),
            Err(e) => {
                let l = format!("{l}; menu not updated: {e}");
                menu = Some(e);
                l
            }
        },
        Ok(l) => l.clone(),
        Err(l) => l.clone(),
    };
    if r.is_ok() {
        log(&line);
    }
    logger(env, host, &format!("{line} (invoked by {})", crate::vm::invoked_by()));
    r.map(|_| (line, menu))
}

/// The target the check named (`TARGET=<vg>/<lv>`), made absent. The name is
/// checked to be one of the layer's two generations before anything is
/// removed: a guard on the one destructive step, not a second derivation.
fn make_room(env: &Env, host: &dyn Host, layer: &str, what: &str, checked: &str) -> Result<String> {
    let t = kv(checked, "TARGET").ok_or_else(|| format!("{what}: refused: the preparation's check named no TARGET"))?;
    let (vg, lv) = t.split_once('/').unwrap_or_default();
    if !lvm_name_ok(vg) || (lv != format!("vm_app_{layer}") && lv != format!("vm_app_{layer}.b")) {
        return Err(format!("{what}: refused: the preparation's check named TARGET={t}, which is not a generation of layer '{layer}'"));
    }
    if !list_lvs(env, host)?.iter().any(|(v, l)| v == vg && l == lv) {
        log(format!("{what}: {t} absent, nothing to remove"));
        return Ok(t.to_string());
    }
    let attr = host.run(&[&env.bin("lvs"), "--noheadings", "-o", "lv_attr", t]).map_err(|e| format!("{what}: refused: {e}"))?.trim().to_string();
    if attr.len() < 10 || attr.as_bytes()[5] != b'-' {
        return Err(format!("{what}: refused: {t}, the generation the meta does not name, has lv_attr '{attr}': open, or not read as closed. Nothing was removed"));
    }
    host.run(&[&env.bin("lvchange"), "-an", t]).map_err(|e| format!("{what}: refused: {t} could not be deactivated: {e}. Nothing was removed"))?;
    host.run(&[&env.bin("lvremove"), "-q", "-y", t]).map_err(|e| format!("{what}: FAILED: {t} is deactivated but was not removed: {e}"))?;
    journal(env, host, &format!("{what}: removed {t}, the generation the meta does not name: no delta backs onto it and nothing had it open"));
    Ok(t.to_string())
}

fn build_inner(env: &Env, host: &dyn Host, layer: &str, rebuild: bool, t0: Instant) -> Result<String> {
    let what = if rebuild { format!("build --rebuild {layer}") } else { format!("build {layer}") };
    let prepare = env.lib("katmate-builder-prepare");
    let mut check = vec![prepare.as_str(), "--check"];
    if rebuild {
        check.push("--rebuild");
    }
    check.push(layer);
    let checked = host.run(&check).map_err(|e| format!("{what}: refused: {e}"))?;
    let u = unit(layer);
    let st = unit_state(&env.systemctl(), &u).map_err(|e| e.0)?;
    if matches!(st.as_str(), "active" | "activating" | "deactivating" | "reloading") {
        return Err(format!("{what}: refused: {u} is {st}; {}", how_to(layer)));
    }
    if rebuild {
        make_room(env, host, layer, &what, &checked)?;
    }

    log(format!("{what}: starting {u}; {}", how_to(layer)));
    let started = host.run(&[&env.bin("systemctl"), "start", &u]);
    if let Err(e) = &started {
        log(format!("{what}: systemctl start {u} failed: {e}"));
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
                return Err(format!("{what}: {} names the log directory '{d}', not one under {}", state_path.display(), root.display()));
            }
            Some(d)
        }
        Some(rec) if started.is_ok() => {
            return Err(format!(
                "{what}: {} names invocation '{}', the unit's is '{id}'; the outcome cannot be attributed. See {}",
                state_path.display(),
                kv(&rec, "INVOCATION_ID").unwrap_or("<none>"),
                journal_hint(layer)
            ))
        }
        _ => None,
    };
    if let Some(d) = &log_dir {
        log(format!("{what}: log {d}"));
    }
    let where_ = || log_dir.as_ref().map_or_else(|| format!("see {}", journal_hint(layer)), |d| format!("log {d}"));

    let mut odd = 0;
    loop {
        if env.interrupted.load(Ordering::SeqCst) {
            return Err(format!("{what}: interrupted; the build goes on in {u}: {}; {}", how_to(layer), where_()));
        }
        let st = unit_state(&env.systemctl(), &u).map_err(|e| e.0)?;
        match st.as_str() {
            "active" | "activating" | "deactivating" | "reloading" => odd = 0,
            "inactive" | "failed" => break,
            other => {
                odd += 1;
                if odd >= 5 {
                    return Err(format!("{what}: systemctl is-active answers '{other}' for {u}; {}", where_()));
                }
            }
        }
        std::thread::sleep(env.poll);
    }
    let secs = t0.elapsed().as_secs();

    let Some(d) = log_dir else {
        let why = started.err().unwrap_or_else(|| "the unit ended without a record of its run".to_string());
        return Err(format!("{what}: FAILED before the build was recorded: {why}; see {}", journal_hint(layer)));
    };
    let result_path = Path::new(&d).join("result");
    let Some(result) = read(&result_path)? else {
        return Err(format!("{what}: FAILED: {} was not written, so the finish did not complete; log {d}", result_path.display()));
    };
    let mut lines = result.lines();
    let first = lines.next().unwrap_or_default();
    let warnings: Vec<&str> = lines.filter_map(|l| l.strip_prefix("WARNING ")).collect();
    let warned = if warnings.is_empty() { String::new() } else { format!("; warnings: {}", warnings.join("; ")) };
    if first != "OK" {
        let why = first.strip_prefix("FAIL ").unwrap_or(first);
        return Err(format!("{what}: FAILED: {why}{warned}; log {d}"));
    }

    // Frozen and with a meta, by the functions that gate an instance's start
    // (ADR-043's note of 2026-10-20).
    let out = host
        .run(&[&env.lib("katmate-check-image"), "--layer", layer])
        .map_err(|e| format!("{what}: FAILED: the build reported OK, but the layer check refused: {e}{warned}; log {d}"))?;
    let (vg, lv) = parse_app_lv(&out).map_err(|e| format!("{what}: FAILED: {e}; log {d}"))?;
    host.run(&[&env.lib("katmate-activate-lvs"), "--layer", layer])
        .map_err(|e| format!("{what}: FAILED: the build reported OK, but the layer is not active and frozen: {e}{warned}; log {d}"))?;
    let meta = env.t2.join(format!("app-{layer}.meta"));
    let renew = if rebuild { format!("; every instance on layer '{layer}' is refused at start until 'katmate-vm renew <name>'") } else { String::new() };
    Ok(format!("{what}: OK, {vg}/{lv} frozen, meta {}, {secs} s{warned}; log {d}{renew}", meta.display()))
}
