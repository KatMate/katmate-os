//! katmate-vm — create, show and delete an AppVM instance over a frozen layer
//! (T4, `/usr/lib/katmate/katmate-vm`; cu4, step 3 of user-created AppVMs),
//! build a layer from its manifest (cu6), and rebuild it and renew its
//! instances' deltas (ADR-045).
//!
//! Usage:
//!   katmate-vm create <name> --layer <layer> [--mem 2G] [--vcpus 2] [--home-size 10G] [--offline] [--reuse-home]
//!   katmate-vm status [<name>]
//!   katmate-vm delete <name> [--purge]
//!   katmate-vm provision <name>      home and delta for a seeded T1 (installer, in arch-chroot)
//!   katmate-vm menu                  the launcher's entries, regenerated from T1 and T2
//!   katmate-vm build <layer>         a layer from its manifest, in katmate-builder@<layer>
//!   katmate-vm build --rebuild <layer>   into the generation its meta does not name
//!   katmate-vm renew <name>          a new delta over the layer's current generation; T1 and home kept
//!
//! Runs as uid 0 and refuses otherwise. T1 is read only through
//! `katmate-t1-read` (R150); the layer is checked by `katmate-check-image
//! --layer` and `katmate-activate-lvs --layer`; the entries are written by
//! `katmate-generate-menu`. `create` and `delete` rewrite the entries too.
//! Exit: 0 done, 1 refused or failed, 2 usage, 3 created or deleted but the
//! entries not updated (the instance is not undone; `katmate-vm menu`
//! recovers).

mod build;
mod host;
mod t1;
mod vm;

use std::process::exit;

const USAGE: &str = "usage: katmate-vm create <name> --layer <layer> [--mem <n>M|G] [--vcpus <n>] [--home-size <n>G] [--offline] [--reuse-home] | \
                     katmate-vm status [<name>] | katmate-vm delete <name> [--purge] | katmate-vm provision <name> | katmate-vm menu | \
                     katmate-vm build [--rebuild] <layer> | katmate-vm renew <name>\n\
                     exit: 0 done, 1 refused or failed, 2 usage, 3 created, deleted or rebuilt but the launcher's entries not \
                     updated: the instance or layer stays as it is, and 'katmate-vm menu' recovers. build: 0 only when the layer \
                     is frozen and its meta written; an interrupted build goes on in its unit (exit 1)";

fn usage(why: &str) -> ! {
    eprintln!("[katmate-vm] USAGE: {why}\n{USAGE}");
    exit(2)
}

fn die(msg: impl std::fmt::Display) -> ! {
    eprintln!("[katmate-vm] FATAL: {msg}");
    exit(1)
}

/// `create`'s and `delete`'s ending: a menu failure is exit 3 (cu5 ruling 5).
fn done(r: vm::Result<Option<String>>) {
    match r {
        Ok(None) => {}
        Ok(Some(why)) => {
            eprintln!("{}", menu_not_updated(&why));
            exit(3)
        }
        Err(e) => die(e),
    }
}

fn menu_not_updated(why: &str) -> String {
    format!(
        "[katmate-vm] MENU: the launcher's entries were not updated: {}. The instance stays as it is; recover with 'katmate-vm menu'",
        why.trim_end_matches('.')
    )
}

/// `create`'s arguments; every option once at most, in any order after the name.
/// An `Err` is a usage error.
fn parse_create(args: &[String]) -> Result<vm::CreateOpts, String> {
    let Some((name, rest)) = args.split_first() else { return Err("create needs a name".into()) };
    let (mut layer, mut mem, mut vcpus, mut home_size) = (None, None, None, None);
    let (mut offline, mut reuse_home) = (false, false);
    let mut it = rest.iter();
    while let Some(a) = it.next() {
        let mut value = |slot: &mut Option<String>| {
            let v = it.next().ok_or_else(|| format!("{a} needs a value"))?;
            match slot.replace(v.clone()) {
                Some(_) => Err(format!("{a} given twice")),
                None => Ok(()),
            }
        };
        match a.as_str() {
            "--layer" => value(&mut layer)?,
            "--mem" => value(&mut mem)?,
            "--vcpus" => value(&mut vcpus)?,
            "--home-size" => value(&mut home_size)?,
            "--offline" if !offline => offline = true,
            "--reuse-home" if !reuse_home => reuse_home = true,
            "--offline" | "--reuse-home" => return Err(format!("{a} given twice")),
            _ => return Err(format!("unknown argument '{a}'")),
        }
    }
    // hs1 ruling 4.
    if reuse_home && home_size.is_some() {
        return Err("--home-size with --reuse-home: a kept home is attached as it is, never resized".into());
    }
    Ok(vm::CreateOpts {
        name: name.clone(),
        layer: layer.ok_or("create needs --layer <layer>")?,
        mem: mem.unwrap_or_else(|| t1::MEM_DEFAULT.to_string()),
        vcpus: vcpus.unwrap_or_else(|| t1::VCPUS_DEFAULT.to_string()),
        home_size: home_size.unwrap_or_else(|| vm::HOME_LV_SIZE.to_string()),
        offline,
        reuse_home,
    })
}

fn main() {
    // SAFETY: geteuid cannot fail.
    if unsafe { libc::geteuid() } != 0 {
        die("must run as uid 0 (sudo /usr/lib/katmate/katmate-vm …): it writes T1, creates and removes LVs, and reads the slot pools");
    }
    let args: Vec<String> = std::env::args().skip(1).collect();
    let env = vm::Env::system();
    let host = host::RealHost;
    let Some((cmd, rest)) = args.split_first() else { usage("no subcommand") };
    match cmd.as_str() {
        "create" => {
            let o = parse_create(rest).unwrap_or_else(|e| usage(&e));
            done(vm::create(&env, &host, &o));
        }
        "provision" => match rest {
            [n] => vm::provision(&env, &host, n).unwrap_or_else(|e| die(e)),
            _ => usage("provision <name>"),
        },
        "delete" => {
            let (name, purge) = match rest {
                [n] => (n, false),
                [n, p] if p == "--purge" => (n, true),
                _ => usage("delete <name> [--purge]"),
            };
            done(vm::delete(&env, &host, name, purge));
        }
        "build" => match rest {
            [layer] if !layer.starts_with('-') => {
                build::install_interrupt_handler().unwrap_or_else(|e| die(e));
                build::build(&env, &host, layer).unwrap_or_else(|e| die(e));
            }
            [flag, layer] if flag == "--rebuild" => {
                build::install_interrupt_handler().unwrap_or_else(|e| die(e));
                if let (_, Some(why)) = build::rebuild(&env, &host, layer).unwrap_or_else(|e| die(e)) {
                    eprintln!(
                        "[katmate-vm] MENU: the launcher's entries were not updated: {}. The rebuilt layer stays as it is; recover with 'katmate-vm menu'",
                        why.trim_end_matches('.')
                    );
                    exit(3)
                }
            }
            _ => usage("build [--rebuild] <layer>"),
        },
        "renew" => match rest {
            [n] => vm::renew(&env, &host, n).unwrap_or_else(|e| die(e)),
            _ => usage("renew <name>"),
        },
        "menu" => match rest {
            [] => vm::menu(&env, &host).unwrap_or_else(|e| die(e)),
            _ => usage("menu takes no argument"),
        },
        "status" => {
            let name = match rest {
                [] => None,
                [n] => Some(n.as_str()),
                _ => usage("status [<name>]"),
            };
            let (rows, errors) = vm::status(&env, &host, name).unwrap_or_else(|e| die(e));
            println!("{}", vm::header());
            for r in &rows {
                println!("{}", vm::fmt_row(r));
            }
            if !errors.is_empty() {
                die(errors.join("; "));
            }
        }
        _ => usage(&format!("unknown subcommand '{cmd}'")),
    }
}

#[cfg(test)]
mod tests;
