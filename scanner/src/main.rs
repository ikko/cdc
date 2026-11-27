//! cdc-scan: the engine behind the `cdc` shell function (std only, no dependencies).
//!
//! Commands used by the shell glue (shell/cdc.bash, shell/cdc.zsh); see core.rs:
//!   cdc-scan go ARGS…        lookup / `-` / `+`: prints `<cursor>\t<dir>` for the glue to cd to
//!   cdc-scan list [SUBSTR] | hist [N] | hist-add DIR | pick | ignores | help | complete WORDS…
//!   cdc-scan init bash|zsh   the glue itself, for `eval "$(cdc-scan init bash)"` (packages, cargo)
//!   cdc-scan --version
//! Raw walk (benchmarks, tests): prints NUL-terminated absolute paths (basenames with --names), newest mtime first.
//!   cdc-scan --root DIR (--stem NAME | --prefix P) [--ignore GLOB]... [--uid N] [--xdev] [--names]
//!            [--limit N] [--threads N] [--quiet] [-v]
//! --stem NAME  : directory name == NAME or NAME.*      --prefix P : name starts with P
//! --ignore GLOB: skip (and do not descend into) names matching GLOB; `*` and `?` only.
//! --uid N      : only report directories owned by uid N or by root (others are still descended into).
//! --xdev       : do not descend into other filesystems (mount points themselves can still match), like find -xdev.

mod core;
mod nfd;
mod walk;

use std::collections::HashSet;
use std::ffi::OsString;
use std::io::Write;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use walk::{Matcher, Rules};

fn die(msg: &str) -> ! {
    eprintln!("cdc-scan: {msg}");
    std::process::exit(2);
}

fn main() {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let rest = || args[1..].to_vec();
    match args.first().and_then(|a| a.to_str()) {
        Some("go") => core::go(rest()),
        Some("list") => core::list(args.get(1).cloned()),
        Some("hist") => core::hist(args.get(1).cloned()),
        Some("hist-add") => {
            let p = args.get(1).unwrap_or_else(|| die("hist-add needs a directory"));
            core::hist_add(&core::hist_file(), p.as_bytes());
        }
        Some("pick") => core::pick(),
        Some("ignores") => core::print_ignores(),
        Some("help") => print!("{}", core::HELP),
        Some("init") => core::init(args.get(1).cloned()),
        Some("complete") => core::complete(rest()),
        _ => raw_walk(args),
    }
}

fn raw_walk(args: Vec<OsString>) {
    let mut root = None;
    let mut matcher = None;
    let mut ign: Vec<Vec<u8>> = Vec::new();
    let (mut names, mut quiet, mut verbose) = (false, false, false);
    let (mut limit, mut threads) = (usize::MAX, 0usize);
    let (mut uid, mut xdev) = (None, false);
    let mut a = args.into_iter();
    while let Some(k) = a.next() {
        let mut val = || a.next().unwrap_or_else(|| die("missing value"));
        match k.to_str().unwrap_or("") {
            "--root" => root = Some(PathBuf::from(val())),
            "--stem" => matcher = Some(Matcher::stem(val().into_vec())),
            "--prefix" => matcher = Some(Matcher::prefix(val().into_vec())),
            "--ignore" => ign.push(val().into_vec()),
            "--limit" => limit = val().to_str().and_then(|s| s.parse().ok()).unwrap_or_else(|| die("bad --limit")),
            "--threads" => {
                threads = val().to_str().and_then(|s| s.parse().ok()).unwrap_or_else(|| die("bad --threads"))
            }
            "--uid" => uid = Some(val().to_str().and_then(|s| s.parse().ok()).unwrap_or_else(|| die("bad --uid"))),
            "--xdev" => xdev = true,
            "--names" => names = true,
            "--quiet" => quiet = true,
            "-v" => verbose = true,
            "--version" => {
                println!("cdc-scan {}", env!("CARGO_PKG_VERSION"));
                return;
            }
            other => die(&format!("unknown argument '{other}'")),
        }
    }
    let root = root.unwrap_or_else(|| die("--root required"));
    let matcher = matcher.unwrap_or_else(|| die("--stem or --prefix required"));
    let dev = if xdev { std::fs::metadata(&root).ok().map(|m| m.dev()) } else { None };
    let rules = Rules { ign: &ign, uid, gids: &[], dev };
    let hits = walk::walk(&root, &matcher, &rules, &walk::Opts { threads, quiet, verbose });
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    let mut seen = HashSet::new();
    let mut n = 0;
    for (_, p) in hits {
        if n >= limit {
            break;
        }
        let b: Vec<u8> = if names {
            p.file_name().map(|f| f.as_bytes().to_vec()).unwrap_or_default()
        } else {
            p.into_os_string().into_vec()
        };
        if names && !seen.insert(b.clone()) {
            continue;
        }
        let _ = out.write_all(&b);
        let _ = out.write_all(&[0]);
        n += 1;
    }
}
