//! katmate-alloc — the slot pool and CID checks for `katmate-launch` (T4,
//! `/usr/lib/katmate/katmate-alloc`). Runs as root under `katmate-launch`;
//! the library is what cu4's CLI links.
//!
//! Usage:
//!   katmate-alloc slot claim   <netvm> <instance>
//!       prints `claimed|kept|stale <slot> <link_id> <owner-instance>`
//!   katmate-alloc slot reclaim <netvm> <slot> <stale-instance> <link_id>
//!   katmate-alloc slot release <netvm> <instance> <link_id>
//!   katmate-alloc slot find    <netvm> <instance>   prints `<slot> <link_id>`, or nothing
//!   katmate-alloc slot list    <netvm>              one line per slot
//!   katmate-alloc slot hold    <netvm> <slot> <holder> <link_id>   a reserved slot only
//!       prints `held <slot> <link_id> <holder>`
//!   katmate-alloc slot unhold  <netvm> <slot> <holder> <link_id>   prints `released <slot>`
//!   katmate-alloc cid check    < pairs              warnings on stderr
//!   katmate-alloc cid next     < pairs              prints the lowest free user CID
//!
//! `pairs` is `<instance> <cid>` per line, read from T1 by the caller with
//! `km_t1_read` (R150). Exit: 0 done, 1 refused, 2 usage.

use katmate_alloc::{cid, is_reserved, unit_live, Claim, Pool, Released};
use std::io::Read;
use std::path::Path;
use std::process::exit;

const RUN_DIR: &str = "/run/katmate";
const SYSTEMCTL: &str = "/usr/bin/systemctl";

fn usage() -> ! {
    eprintln!(
        "usage: katmate-alloc slot claim <netvm> <instance> | slot reclaim <netvm> <slot> <instance> <link_id> | \
         slot release <netvm> <instance> <link_id> | slot find <netvm> <instance> | slot list <netvm> | \
         slot hold <netvm> <slot> <holder> <link_id> | slot unhold <netvm> <slot> <holder> <link_id> | \
         cid check | cid next"
    );
    exit(2)
}

fn die(msg: impl std::fmt::Display) -> ! {
    eprintln!("[katmate-alloc] FATAL: {msg}");
    exit(1)
}

/// An owner is live while its instance's routed unit is ([`unit_live`]).
fn is_live(instance: &str) -> bool {
    unit_live(Path::new(SYSTEMCTL), &format!("katmate-app-routed@{instance}.service")).unwrap_or_else(|e| die(e))
}

fn link_id(s: &str) -> u32 {
    s.parse().unwrap_or_else(|_| die(format!("LINK_ID '{s}' is not a decimal u32")))
}

fn pairs() -> Vec<cid::Entry> {
    let mut text = String::new();
    std::io::stdin().read_to_string(&mut text).unwrap_or_else(|e| die(format!("cannot read stdin: {e}")));
    cid::parse_pairs(&text).unwrap_or_else(|e| die(e))
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let a: Vec<&str> = args.iter().map(String::as_str).collect();
    let pool = |netvm: &str| Pool::new(Path::new(RUN_DIR), netvm).unwrap_or_else(|e| die(e));
    match a.as_slice() {
        ["slot", "claim", netvm, instance] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            let (state, slot, owner) = match l.claim(instance, &is_live).unwrap_or_else(|e| die(e)) {
                Claim::Claimed { slot, owner } => ("claimed", slot, owner),
                Claim::Kept { slot, owner } => ("kept", slot, owner),
                Claim::Stale { slot, owner } => ("stale", slot, owner),
            };
            println!("{state} {slot} {} {}", owner.link_id, owner.instance);
        }
        ["slot", "reclaim", netvm, slot, instance, id] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            let stale = katmate_alloc::Owner { instance: instance.to_string(), link_id: link_id(id) };
            l.reclaim(slot, &stale, &is_live).unwrap_or_else(|e| die(e));
        }
        ["slot", "release", netvm, instance, id] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            match l.release(instance, link_id(id)).unwrap_or_else(|e| die(e)) {
                Released::Removed { slot } => println!("removed {slot}"),
                Released::Absent => println!("absent"),
            }
        }
        ["slot", "find", netvm, instance] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            if let Some((slot, owner)) = l.find(instance).unwrap_or_else(|e| die(e)) {
                println!("{slot} {}", owner.link_id);
            }
        }
        ["slot", "hold", netvm, slot, holder, id] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            let o = l.hold(slot, holder, link_id(id)).unwrap_or_else(|e| die(e));
            println!("held {slot} {} {}", o.link_id, o.instance);
        }
        ["slot", "unhold", netvm, slot, holder, id] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            l.unhold(slot, holder, link_id(id)).unwrap_or_else(|e| die(e));
            println!("released {slot}");
        }
        ["slot", "list", netvm] => {
            let p = pool(netvm);
            let l = p.lock().unwrap_or_else(|e| die(e));
            for (slot, owner) in l.owners().unwrap_or_else(|e| die(e)) {
                let tag = if is_reserved(slot) { " (reserved)" } else { "" };
                match owner {
                    Some(o) => println!("{slot} {} {}{tag}", o.instance, o.link_id),
                    None => println!("{slot} free{tag}"),
                }
            }
        }
        ["cid", "check"] => {
            let r = cid::check(&pairs());
            for w in &r.warnings {
                eprintln!("[katmate-alloc] WARNING: {w}");
            }
            if !r.errors.is_empty() {
                die(r.errors.join("; "));
            }
        }
        ["cid", "next"] => println!("{}", cid::next(&pairs()).unwrap_or_else(|e| die(e))),
        _ => usage(),
    }
}
