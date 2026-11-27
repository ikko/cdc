//! The shell-independent part of cdc: lookup (cache, then walk), history, listing, completion, ignores, help.
//! The shell glue (shell/cdc.bash, shell/cdc.zsh) only changes directory and keeps the per-shell cursor; it calls
//! `cdc-scan <command>` with CDC_PWD (logical $PWD) and CDC_TS (cursor) in the environment.
//! Files: cache `${CDC_CACHE:-~/.local/cdc.dirs}` (newest discovered first, ≤ 5000 lines), history
//! `${CDC_HISTORY:-~/.local/cdc.history}` (`<epoch µs>\t<path>`, 0600, cut to 1000 lines past 2000),
//! ignores `${CDC_IGNORE:-~/.cdcignore}`, walk records `${CDC_WALKS:-~/.local/cdc.walks}` (`<epoch s>\t<name>\t<root>`).
//! Paths are bytes; a path containing a newline is skipped.

use crate::walk::{self, Matcher, Rules, Verdict};
use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::io::Write;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub const CACHE_MAX: usize = 5000;
pub const HIST_MAX: usize = 2000;
pub const HIST_KEEP: usize = 1000;
pub const WALKS_MAX: usize = 1000; // walk records kept (one per root + name)
pub const WALK_KEEP: usize = 100; // newest matches of one walk that enter the cache: `lib` must not evict everything
const USAGE: &str = "usage: cdc [-r] [-v] [-p] [<from> | -g] <name|stem> | cdc [-p] - | + | -u | -l | -H | -i | -h";
const OPTIONS: &[&str] = &["-r", "-g", "-v", "-p", "-u", "-l", "-H", "-i", "-h", "--help", "--"];

/// Built-in ignores: VCS metadata, package stores, build caches and toolchain homes whose NAME is unambiguous.
/// Generic names (target build dist vendor deps out bin pkg go) are left out: users cd into those.
const BUILTIN_IGNORES: &str = "
.git .hg .svn .bzr
.cache *.bak backup_of_*
node_modules .npm .yarn .pnpm-store bower_components .next .nuxt .svelte-kit .angular .parcel-cache .turbo .nvm .volta .bun
.venv venv __pycache__ __pypackages__ site-packages *.egg-info .mypy_cache .pytest_cache .ruff_cache .tox .nox .hypothesis .ipynb_checkpoints .pyenv .conda
.cargo .rustup
.gradle .m2 .ivy2 .sbt .bloop .metals .sdkman
.bundle .gem .rbenv .rvm
.composer
.stack .stack-work .cabal dist-newstyle .ghcup
_build .hex .mix
.dart_tool .pub-cache
.build .swiftpm DerivedData
.nuget
.zig-cache zig-cache
_opam .opam
.julia
.ccache CMakeFiles
.terraform .direnv .vagrant .asdf
";

pub const HELP: &str = r#"cdc – change directory to the Current one (shell function + cdc-scan; bash and zsh). man cdc

USAGE
  cdc [from] <name|stem>   cd to the NEWEST (by mtime) directory below <from> named <name> or <name>.*
                         <from> is an existing directory (default $CDC_ROOT, else $HOME):  cdc . folder = below $PWD,
                         cdc ~/code app, cdc .. x.   cdc folder.1 -> .../folder.1   cdc folder -> .../folder.2 (newest)
  cdc -g <name|stem>   search from the [g]it repository root (takes no <from>)
  cdc -r [from] <name|stem>  RESCAN: drop cached matches below the search root, walk the tree again, refresh the cache
  cdc -v ...           say how the answer was found, on stderr: from the cache (matches, last walk) or by a walk
                         (threads, idle cores, dirs, time)
  cdc -p ...           print the directory landed in, like pwd (on stderr); CDC_PRINT=1 makes it the default.
                         Also with - and +; the fzf picker stays silent (-r -g -v -p combine: cdc -r -g src)
  cdc -u [args]        update cdc from where install.sh installed it (git or the GitHub release), load it in this
                         shell, then run 'cdc args' if given. Rerunning install.sh does the same: it updates in place.
                         A package updates with its manager
  cdc                  (no argument, needs fzf) pick interactively: history newest first, then the cache
  cdc -                back in history (previous existing directory)      cdc +   forward
  cdc -l [substr]      list the cache (all roots); vanished directories are flagged [missing]
  cdc -H [n]           show last n (default 20) history lines; '>' marks this shell's position.
                         A header says when older lines are left out
  cdc -i               list the active ignore globs
  cdc -h, --help       this text            cdc -- <name>   when <name> starts with '-'
  cdc <TAB>            complete dir names: live scan for the typed prefix, cached names for an empty one;
                         'cdc -<TAB>' offers the options; names come from the default root, from <from>, or after -g from the git root

HOW IT WORKS
  1. Cache lookup: cached dirs below the root named <name>|<name>.*; vanished or ignored ones are purged; newest wins.  ~ms
     Used only if <name> was walked at or above this root within CDC_TTL hours (default 24). A new sibling of a
     cached match (folder.3 next to folder.2) is seen at once: its parent changed since that walk.
  2. Otherwise a full walk of the root by cdc-scan (Rust, parallel); its newest 100 matches are cached; newest wins.
     The walk starts with one thread and, if it outlasts 50 ms, samples /proc/stat: it adds as many threads as there
     are idle cores, so a busy machine is not starved and an idle one is used fully (no /proc/stat: all cores, on
     Apple Silicon the performance cores: the efficiency cores slow the walk down). On a TTY a transient line
     shows the thread count while scanning and is erased afterwards; -v keeps a summary.
  Consequence of 1: a match created elsewhere (a new checkout, not next to a cached one) is seen after the TTL, or
  at once with 'cdc -r <name>'.
  <name> is literal (no globs); <name>.* matches at the dot boundary: 'folder' never matches 'folderly'.
  Case-sensitive, also on macOS. Accented Latin letters match in either Unicode form: 'árvíz' typed (precomposed)
  finds a directory stored decomposed (a + U+0301, as HFS+ copies are), and the other way round.

IGNORE
  Matching directories are neither entered nor offered. Built-in: VCS metadata (.git ...), package stores, build
  caches and toolchain homes of the common languages (node_modules .venv __pycache__ .cargo .gradle .m2 .stack ...);
  'cdc -i' prints the active list. In ~/.cdcignore: one glob per line adds it, '!glob' drops a built-in, # comments.
  Globs support * and ? and match a single name, not a path. Generic names (target build dist vendor deps out bin
  pkg go) are not built in. A directory reachable only through an ignored name cannot be reached with cdc: use cd.

OWNERSHIP
  Only directories owned by you or by root can be the answer. Below another user's directory (under the search
  root) yours count only if its group is one of your supplementary groups (a shared project directory; your
  primary group does not count): a directory's owner can swap what is in it. This stops name squatting in shared trees (cdc /tmp build). CDC_ANY_OWNER=1 lifts it.

HISTORY
  Every successful 'cdc <name>' and, via the prompt hook, every plain 'cd' is appended to a file shared by all
  shells (consecutive duplicates skipped). '-' and '+' walk it with a per-shell cursor, skipping directories that
  no longer exist; they do not append. A new 'cdc <name>' or 'cd' resets the cursor to the end (like a browser
  dropping its forward stack). The hook is installed when cdc is sourced in an interactive shell.

FILES / ENV
  ${CDC_CACHE:-~/.local/cdc.dirs}       cache, newest discovered first, max 5000 lines
  ${CDC_HISTORY:-~/.local/cdc.history}  history "<epoch µs><TAB><path>", cut to 1000 lines past 2000
  ${CDC_IGNORE:-~/.cdcignore}           extra ignore globs
  ${CDC_WALKS:-~/.local/cdc.walks}      when each name was last walked below which root, max 1000 lines
  CDC_TTL                               hours a walk keeps the cache trusted for its name (default 24; 0 = always)
  CDC_ROOT                              default search root, a directory (default $HOME)
  CDC_SCAN                              path of cdc-scan (default: next to the sourced file)
  CDC_ANY_OWNER=1                       accept directories owned by other users too
  CDC_XDEV=1                            stay on the root's filesystem: mounts (NFS, sshfs) are not entered;
                                        recommended when slow or flaky network mounts live below the root
  CDC_PRINT=1                           always print the directory landed in (as -p)
                                        (switches: unset, empty or 0 = off)

SETUP  install.sh sources the glue from ~/.bashrc / ~/.zshrc. Without it (a package, cargo build), one line:
  eval "$(cdc-scan init bash)"   in ~/.bashrc        eval "$(cdc-scan init zsh)"   in ~/.zshrc
  Remove: install.sh --uninstall (keeps and names the four files above; --purge removes them too).

EXIT  0 ok · 1 not found / nothing to navigate · 2 usage
      cdc -u: 1 not installed by install.sh, else the installer's: 4 no engine, 5 fetch failed, 6 install running,
      7 the source is older than the install
LIMITS  paths containing a newline are skipped (a line-based cache cannot hold them).
"#;

const GLUE_BASH: &str = include_str!("../../shell/cdc.bash");
const GLUE_ZSH: &str = include_str!("../../shell/cdc.zsh");
const INIT_MARK: &str = "# @init:";

/// The glue for `eval "$(cdc-scan init bash|zsh)"`. A sourced glue finds the engine (and man page) from its own
/// path; an eval'd one has none, so the marked `_CDC_DIR=` line gets this binary's directory, single-quoted.
pub fn init_glue(glue: &str, dir: &[u8]) -> Vec<u8> {
    let mut o = Vec::new();
    for l in glue.split_inclusive('\n') {
        match (l.contains(INIT_MARK), l.find('=')) {
            (true, Some(eq)) => {
                o.extend_from_slice(&l.as_bytes()[..=eq]);
                o.push(b'\'');
                for &c in dir {
                    if c == b'\'' {
                        o.extend_from_slice(b"'\\''")
                    } else {
                        o.push(c)
                    }
                }
                o.extend_from_slice(b"'\n");
            }
            _ => o.extend_from_slice(l.as_bytes()),
        }
    }
    o
}

pub fn init(sh: Option<OsString>) -> ! {
    let glue = match sh.as_deref().and_then(|s| s.to_str()) {
        Some("bash") => GLUE_BASH,
        Some("zsh") => GLUE_ZSH,
        _ => fail(2, "usage: eval \"$(cdc-scan init bash)\"   (or zsh)"),
    };
    let exe = std::env::current_exe().unwrap_or_else(|e| fail(1, &format!("cdc-scan: {e}")));
    let dir = exe.parent().unwrap_or(Path::new("/"));
    let _ = std::io::stdout().write_all(&init_glue(glue, dir.as_os_str().as_bytes()));
    std::process::exit(0);
}

/// Exit with a message (stderr) and code.
fn fail(code: i32, msg: &str) -> ! {
    if !msg.is_empty() {
        eprintln!("{msg}");
    }
    std::process::exit(code);
}

fn env(k: &str) -> Option<OsString> {
    std::env::var_os(k).filter(|v| !v.is_empty())
}

/// A switch variable (`CDC_XDEV`, `CDC_ANY_OWNER`, `CDC_PRINT`): on unless unset, empty or `0`.
fn flag(k: &str) -> bool {
    on(env(k))
}

fn on(v: Option<OsString>) -> bool {
    v.is_some_and(|v| v != "0")
}

fn home() -> PathBuf {
    env("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

fn file(var: &str, rel: &str) -> PathBuf {
    env(var).map(PathBuf::from).unwrap_or_else(|| home().join(rel))
}

pub fn cache_file() -> PathBuf {
    file("CDC_CACHE", ".local/cdc.dirs")
}
pub fn hist_file() -> PathBuf {
    file("CDC_HISTORY", ".local/cdc.history")
}
pub fn walks_file() -> PathBuf {
    file("CDC_WALKS", ".local/cdc.walks")
}

fn now_s() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// How long a walk is trusted, from CDC_TTL in hours (default 24); `0` = forever.
fn ttl() -> Option<u64> {
    match env("CDC_TTL").and_then(|v| v.to_str().and_then(|s| s.trim().parse::<u64>().ok())) {
        Some(0) => None,
        Some(h) => Some(h.saturating_mul(3600)),
        None => Some(24 * 3600),
    }
}

/// A walk record line: `<epoch s>\t<name>\t<root>` (the root last: it may contain tabs; names with a tab or
/// newline and roots with a newline are not recorded, so such lookups simply walk every time).
fn walk_key(root: &Path, name: &[u8]) -> Option<Vec<u8>> {
    let r = root.as_os_str().as_bytes();
    if name.iter().any(|&c| c == b'\t' || c == b'\n') || r.contains(&b'\n') {
        return None;
    }
    let mut k = name.to_vec();
    k.push(b'\t');
    k.extend_from_slice(r);
    Some(k)
}

/// Remember that `root` was walked for `name` at `t`: newest first, one line per (name, root), capped.
pub fn walk_record(f: &Path, root: &Path, name: &[u8], t: u64) {
    let Some(key) = walk_key(root, name) else { return };
    let mut line = format!("{t}\t").into_bytes();
    line.extend_from_slice(&key);
    let old = lines(f);
    let kept = std::iter::once(line.as_slice())
        .chain(old.iter().map(|l| l.as_slice()).filter(|l| split_tab(l).1 != key.as_slice()))
        .take(WALKS_MAX);
    write_atomic(f, &join_lines(kept));
}

/// When `name` was last walked at or above `root` (the newest such record), if that is within `ttl` of `now`.
pub fn covered_since(recs: &[Vec<u8>], root: &Path, name: &[u8], now: u64, ttl: Option<u64>) -> Option<u64> {
    let r = root.as_os_str().as_bytes();
    recs.iter()
        .filter_map(|l| {
            let (t, rest) = split_tab(l);
            let (n, above) = split_tab(rest);
            let at_or_above =
                r == above || (r.starts_with(above) && (above.ends_with(b"/") || r.get(above.len()) == Some(&b'/')));
            (n == name && at_or_above).then(|| ts_num(t) as u64)
        })
        .max()
        .filter(|&t| ttl.map_or(true, |l| now.saturating_sub(t) < l))
}

/// Matches next to the valid cached ones that appeared since the walk at `since` (their parent's mtime changed):
/// one `read_dir` per changed parent. The usual case: folder.3 created next to the cached folder.2.
fn new_siblings(valid: &[Vec<u8>], since: u64, root: &Path, m: &Matcher, r: &Rules) -> Vec<(SystemTime, Vec<u8>)> {
    let known: HashSet<&[u8]> = valid.iter().map(|v| v.as_slice()).collect();
    let mut parents: Vec<&[u8]> = valid.iter().map(|v| &v[..v.iter().rposition(|&c| c == b'/').unwrap_or(0)]).collect();
    parents.sort_unstable();
    parents.dedup();
    let mut out = Vec::new();
    for p in parents {
        let changed = std::fs::metadata(os(p)).map(|md| md.mtime() >= since as i64).unwrap_or(false);
        let Ok(rd) = (if changed { std::fs::read_dir(os(p)) } else { continue }) else { continue };
        for e in rd.flatten() {
            let path = e.path().into_os_string().into_vec();
            let skip = e.file_type().map_or(true, |t| !t.is_dir()) || path.contains(&b'\n'); // S13, like the walk
            if skip || !m.is_match(basename(&path)) || known.contains(&path[..]) {
                continue;
            }
            if let Verdict::Valid(t) = walk::verdict(root, &os(&path), r) {
                out.push((t, path));
            }
        }
    }
    out
}

/// The shell's logical working directory (CDC_PWD from the glue), else the process cwd.
fn pwd() -> PathBuf {
    env("CDC_PWD")
        .or_else(|| env("PWD"))
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_else(|_| PathBuf::from("/")))
}

/// `cd -L` semantics without changing directory: absolute or relative to `base`, `.` and `..` removed lexically.
pub fn normalize(base: &Path, p: &Path) -> PathBuf {
    let mut out = PathBuf::from("/");
    let full = if p.is_absolute() { p.to_path_buf() } else { base.join(p) };
    for c in full.components() {
        match c {
            std::path::Component::ParentDir => {
                out.pop();
            }
            std::path::Component::Normal(n) => out.push(n),
            _ => {}
        }
    }
    out
}

/// A directory argument (`<from>`, CDC_ROOT) resolved like the shell's `cd`; None if it is not a directory.
fn dir_arg(p: &OsStr) -> Option<PathBuf> {
    let d = normalize(&pwd(), Path::new(p));
    d.is_dir().then_some(d)
}

fn lines(path: &Path) -> Vec<Vec<u8>> {
    std::fs::read(path)
        .map(|b| b.split(|&c| c == b'\n').filter(|l| !l.is_empty()).map(<[u8]>::to_vec).collect())
        .unwrap_or_default()
}

/// Replace `path` atomically (temp file in the same directory, mode 0600, then rename).
fn write_atomic(path: &Path, data: &[u8]) {
    let dir = path.parent().unwrap_or(Path::new("."));
    let _ = std::fs::create_dir_all(dir);
    let seed = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.subsec_nanos()).unwrap_or(0) ^ std::process::id();
    for i in 0..100u32 {
        let mut tmp = path.as_os_str().to_os_string();
        tmp.push(format!(".{:08x}", seed.wrapping_add(i.wrapping_mul(2654435761))));
        let tmp = PathBuf::from(tmp);
        let f = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&tmp);
        if let Ok(mut f) = f {
            if f.write_all(data).is_ok() && std::fs::rename(&tmp, path).is_ok() {
                return;
            }
            let _ = std::fs::remove_file(&tmp);
            return;
        }
    }
}

fn join_lines<'a>(it: impl IntoIterator<Item = &'a [u8]>) -> Vec<u8> {
    let mut out = Vec::new();
    for l in it {
        out.extend_from_slice(l);
        out.push(b'\n');
    }
    out
}

/// New paths go in front; duplicates keep their first (newest) position; capped at CACHE_MAX lines.
pub fn cache_add(cache: &Path, new: &[Vec<u8>]) {
    let old = lines(cache);
    let mut seen = HashSet::new();
    let kept: Vec<&[u8]> = new
        .iter()
        .filter(|l| !l.contains(&b'\n')) // never written: it would read back as two lines (S13, backstop)
        .chain(old.iter())
        .filter(|l| seen.insert(l.as_slice()))
        .take(CACHE_MAX)
        .map(|l| l.as_slice())
        .collect();
    write_atomic(cache, &join_lines(kept));
}

pub fn cache_del(cache: &Path, gone: &[Vec<u8>]) {
    if gone.is_empty() || !cache.exists() {
        return;
    }
    let gone: HashSet<&[u8]> = gone.iter().map(|g| g.as_slice()).collect();
    let old = lines(cache);
    write_atomic(cache, &join_lines(old.iter().map(|l| l.as_slice()).filter(|l| !gone.contains(l))));
}

fn now_us() -> u128 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_micros()).unwrap_or(0)
}

fn split_tab(l: &[u8]) -> (&[u8], &[u8]) {
    match l.iter().position(|&c| c == b'\t') {
        Some(i) => (&l[..i], &l[i + 1..]),
        None => (l, &[]),
    }
}

fn ts_num(ts: &[u8]) -> u128 {
    std::str::from_utf8(ts).ok().and_then(|s| s.parse().ok()).unwrap_or(0)
}

/// Append `p` unless it is the last entry; created private (0600, the history reveals where you work); trimmed.
pub fn hist_add(h: &Path, p: &[u8]) {
    if p.contains(&b'\n') {
        return; // one line per entry (SECURITY.md S13)
    }
    if let Some(d) = h.parent() {
        let _ = std::fs::create_dir_all(d);
    }
    let old = lines(h);
    if old.last().map(|l| split_tab(l).1) == Some(p) {
        return;
    }
    let mut line = format!("{}\t", now_us()).into_bytes();
    line.extend_from_slice(p);
    line.push(b'\n');
    if let Ok(mut f) = std::fs::OpenOptions::new().append(true).create(true).mode(0o600).open(h) {
        let _ = f.write_all(&line); // one write: concurrent shells append whole lines
    }
    if old.len() + 1 > HIST_MAX {
        let all = lines(h);
        write_atomic(h, &join_lines(all[all.len().saturating_sub(HIST_KEEP)..].iter().map(|l| l.as_slice())));
    }
}

/// Active ignore globs: built-ins, then ~/.cdcignore (`#` comments, `!glob` drops a glob), deduplicated.
pub fn ignores() -> Vec<Vec<u8>> {
    let mut add: Vec<Vec<u8>> = BUILTIN_IGNORES.split_whitespace().map(|g| g.as_bytes().to_vec()).collect();
    let mut drop = HashSet::new();
    for l in lines(&file("CDC_IGNORE", ".cdcignore")) {
        let l = &l[..l.iter().position(|&c| c == b'#').unwrap_or(l.len())];
        let l = l.trim_ascii();
        if let Some(g) = l.strip_prefix(b"!") {
            drop.insert(g.to_vec());
        } else if !l.is_empty() {
            add.push(l.to_vec());
        }
    }
    let mut seen = HashSet::new();
    add.into_iter().filter(|g| !drop.contains(g) && seen.insert(g.clone())).collect()
}

extern "C" {
    fn getuid() -> u32; // libc, always linked; std has no safe wrapper
    fn getgid() -> u32;
    fn getegid() -> u32;
    fn getgroups(n: i32, list: *mut u32) -> i32;
}

/// Groups whose members are trusted as owners of a directory above a match: the supplementary ones. The primary
/// group is left out: where it is private nobody else is in it, and where it is one group for all (`users`, macOS
/// `staff`) trusting it would trust everyone (SECURITY.md S18).
pub fn trusted_groups(all: &[u32], primary: &[u32]) -> Vec<u32> {
    all.iter().copied().filter(|g| !primary.contains(g)).collect()
}

/// The trusted groups of this process, asked once.
fn my_groups() -> &'static [u32] {
    static G: std::sync::OnceLock<Vec<u32>> = std::sync::OnceLock::new();
    G.get_or_init(|| {
        // SAFETY: getgroups(0, _) only counts; the second call writes at most v.len() gids into v
        let n = unsafe { getgroups(0, std::ptr::null_mut()) }.max(0) as usize;
        let mut v = vec![0u32; n];
        let n = unsafe { getgroups(v.len() as i32, v.as_mut_ptr()) }.max(0) as usize;
        v.truncate(n);
        trusted_groups(&v, &[unsafe { getgid() }, unsafe { getegid() }])
    })
}

fn rules_env<'a>(ign: &'a [Vec<u8>], root: &Path) -> Rules<'a> {
    let uid = if flag("CDC_ANY_OWNER") { None } else { Some(unsafe { getuid() }) };
    let dev = if flag("CDC_XDEV") { std::fs::metadata(root).ok().map(|m| m.dev()) } else { None };
    Rules { ign, uid, gids: my_groups(), dev }
}

fn basename(p: &[u8]) -> &[u8] {
    &p[p.iter().rposition(|&c| c == b'/').map_or(0, |i| i + 1)..]
}

/// Cached paths strictly below `root` whose basename is `name` or `name.*`.
fn cached_below(cache: &[Vec<u8>], root: &Path, m: &Matcher) -> Vec<Vec<u8>> {
    let mut pre = root.as_os_str().as_bytes().to_vec();
    if pre.last() != Some(&b'/') {
        pre.push(b'/');
    }
    cache.iter().filter(|l| l.len() > pre.len() && l.starts_with(&pre) && m.is_match(basename(l))).cloned().collect()
}

fn os(b: &[u8]) -> PathBuf {
    PathBuf::from(OsString::from_vec(b.to_vec()))
}

/// Print `<cursor>\t<path>` for the glue to cd to, then exit 0. `print` (-p, CDC_PRINT): the path also goes to
/// stderr, quoted like `-l` if it holds control characters (stdout is the glue's channel).
fn goto(ts: &[u8], p: &[u8], print: bool) -> ! {
    if print {
        let mut e = std::io::stderr().lock();
        let _ = e.write_all(&show(p)).and_then(|_| e.write_all(b"\n"));
    }
    let mut o = std::io::stdout().lock();
    let _ =
        o.write_all(ts).and_then(|_| o.write_all(b"\t")).and_then(|_| o.write_all(p)).and_then(|_| o.write_all(b"\n"));
    let _ = o.flush();
    std::process::exit(0);
}

/// `cdc - | +`: nearest existing history entry != $PWD before/after this shell's cursor (CDC_TS).
fn nav(back: bool, print: bool) -> ! {
    let h = lines(&hist_file());
    if h.is_empty() {
        fail(1, "cdc: no history");
    }
    let cur = env("CDC_TS").map(|c| ts_num(c.as_bytes()));
    if !back && cur.is_none() {
        fail(1, "cdc: no later existing entry in history");
    }
    let here = pwd();
    let ok = |l: &&Vec<u8>| {
        let (ts, p) = split_tab(l);
        let t = ts_num(ts);
        let side = if back { t < cur.unwrap_or(u128::MAX) } else { t > cur.unwrap() };
        side && os(p).is_dir() && os(p) != here
    };
    let hit = if back { h.iter().rev().find(ok) } else { h.iter().find(ok) };
    match hit {
        Some(l) => {
            let (ts, p) = split_tab(l);
            goto(ts, p, print)
        }
        None => fail(1, &format!("cdc: no {} existing entry in history", if back { "earlier" } else { "later" })),
    }
}

fn git_root() -> Option<PathBuf> {
    let o = std::process::Command::new("git")
        .args(["rev-parse", "--show-toplevel"])
        .current_dir(pwd())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    let mut s = o.stdout;
    while s.last() == Some(&b'\n') {
        s.pop();
    }
    (o.status.success() && !s.is_empty()).then(|| logical_ancestor(&pwd(), &os(&s)))
}

/// git prints the physical top level; the ancestor of the logical `cwd` that is the same directory keeps the path
/// the user cd'd through (macOS: /tmp -> /private/tmp, /var -> /private/var; any symlinked dir). None: `top`.
fn logical_ancestor(cwd: &Path, top: &Path) -> PathBuf {
    let Ok(t) = std::fs::canonicalize(top) else { return top.to_path_buf() };
    cwd.ancestors().find(|a| std::fs::canonicalize(a).is_ok_and(|c| c == t)).unwrap_or(top).to_path_buf()
}

fn default_root() -> PathBuf {
    env("CDC_ROOT").map(PathBuf::from).unwrap_or_else(home)
}

/// `cdc [-r] [-v] [-p] [-g] [--] [from] name | [-p] - | [-p] +`: prints `<cursor>\t<dir>` (cursor empty for a
/// lookup).
pub fn go(args: Vec<OsString>) -> ! {
    let mut a = args.as_slice();
    let (mut fresh, mut verbose, mut print, mut git, mut ended) = (false, false, flag("CDC_PRINT"), None, false);
    while let Some(f) = a.first() {
        match f.as_bytes() {
            b"-r" => fresh = true,
            b"-v" => verbose = true,
            b"-p" => print = true,
            b"-g" => git = Some(git_root().unwrap_or_else(|| fail(2, "cdc: not in a git repository"))),
            b"--" => {
                a = &a[1..];
                ended = true;
                break;
            }
            o if o.len() > 1 && o[0] == b'-' => {
                fail(2, &format!("cdc: unknown option '{}' (cdc -h)", f.to_string_lossy()))
            }
            _ => break,
        }
        a = &a[1..];
    }
    if let (false, [d]) = (ended, a) {
        if d == "-" || d == "+" {
            if fresh || git.is_some() {
                fail(2, USAGE);
            }
            nav(d == "-", print);
        }
    }
    let root_arg = git.clone().unwrap_or_else(default_root);
    let mut root = match dir_arg(root_arg.as_os_str()) {
        Some(r) => r,
        None => fail(2, &format!("cdc: root '{}' (CDC_ROOT) is not a directory", root_arg.display())),
    };
    if a.len() >= 2 {
        if a.len() != 2 || git.is_some() {
            fail(2, USAGE);
        }
        root =
            dir_arg(&a[0]).unwrap_or_else(|| fail(2, &format!("cdc: '{}' is not a directory", a[0].to_string_lossy())));
        a = &a[1..];
    }
    let name = match a.first() {
        Some(n) if !n.is_empty() => n.as_bytes().to_vec(),
        _ => fail(2, USAGE),
    };
    let m = Matcher::stem(name.clone());
    let t0 = std::time::Instant::now();
    let (cf, ign) = (cache_file(), ignores());
    let rules = rules_env(&ign, &root);
    let cached = cached_below(&lines(&cf), &root, &m);
    let (wf, now) = (walks_file(), now_s());
    // the cache answers only if this name was walked at or above this root within CDC_TTL hours
    let since = if fresh { None } else { covered_since(&lines(&wf), &root, &name, now, ttl()) };
    let mut best: Option<(SystemTime, Vec<u8>)> = None;
    let better = |best: &Option<(SystemTime, Vec<u8>)>, t: SystemTime, p: &Vec<u8>| {
        best.as_ref().map_or(true, |(bt, bp)| t > *bt || (t == *bt && p < bp))
    };
    if fresh {
        cache_del(&cf, &cached);
    } else if let (Some(since), false) = (since, cached.is_empty()) {
        let (mut dead, mut valid) = (Vec::new(), Vec::new());
        for p in cached {
            match walk::verdict(&root, &os(&p), &rules) {
                Verdict::Valid(t) => {
                    if better(&best, t, &p) {
                        best = Some((t, p.clone()));
                    }
                    valid.push(p);
                }
                Verdict::Purge => dead.push(p),
                Verdict::Skip => {}
            }
        }
        cache_del(&cf, &dead);
        let new = new_siblings(&valid, since, &root, &m, &rules);
        for (t, p) in &new {
            if better(&best, *t, p) {
                best = Some((*t, p.clone()));
            }
        }
        if verbose && best.is_some() {
            // -v must say how the answer was found also when no walk ran (the walk prints its own summary)
            let age = now.saturating_sub(since);
            let age = if age < 3600 { format!("{} min", age / 60) } else { format!("{} h", age / 3600) };
            eprintln!(
                "cdc-scan: cache, {} cached matches, {} new siblings, walked {age} ago, {:.3}s (cdc -r rescans)",
                valid.len(),
                new.len(),
                t0.elapsed().as_secs_f64()
            );
        }
        if !new.is_empty() {
            cache_add(&cf, &new.into_iter().map(|(_, p)| p).collect::<Vec<_>>());
        }
    }
    let target = match best {
        Some((_, p)) => p,
        None => {
            let hits = walk::walk(&root, &m, &rules, &walk::Opts { threads: 0, quiet: false, verbose });
            let all: Vec<Vec<u8>> =
                hits.into_iter().take(WALK_KEEP).map(|(_, p)| p.into_os_string().into_vec()).collect();
            walk_record(&wf, &root, &name, now);
            if all.is_empty() {
                fail(1, &format!("cdc: '{}' not found", String::from_utf8_lossy(&name)));
            }
            cache_add(&cf, &all);
            all[0].clone()
        }
    };
    hist_add(&hist_file(), &target);
    goto(b"", &target, print)
}

/// A path for the terminal: control characters (ESC sequences in a hostile name) shown as bash's `$'…'` quoting.
pub fn show(p: &[u8]) -> Vec<u8> {
    if !p.iter().any(|&c| c < 0x20 || c == 0x7f) {
        return p.to_vec();
    }
    let mut o = b"$'".to_vec();
    for &c in p {
        match c {
            0x07 => o.extend_from_slice(b"\\a"),
            0x08 => o.extend_from_slice(b"\\b"),
            0x1b => o.extend_from_slice(b"\\E"),
            0x0c => o.extend_from_slice(b"\\f"),
            b'\n' => o.extend_from_slice(b"\\n"),
            b'\r' => o.extend_from_slice(b"\\r"),
            b'\t' => o.extend_from_slice(b"\\t"),
            0x0b => o.extend_from_slice(b"\\v"),
            b'\\' => o.extend_from_slice(b"\\\\"),
            b'\'' => o.extend_from_slice(b"\\'"),
            c if c < 0x20 || c == 0x7f => o.extend_from_slice(format!("\\{c:03o}").as_bytes()),
            c => o.push(c),
        }
    }
    o.push(b'\'');
    o
}

fn out_lines(ls: impl IntoIterator<Item = Vec<u8>>) {
    let mut o = std::io::BufWriter::new(std::io::stdout().lock());
    for l in ls {
        let _ = o.write_all(&l).and_then(|_| o.write_all(b"\n"));
    }
}

/// `cdc -l [substr]`
pub fn list(sub: Option<OsString>) -> ! {
    let c = lines(&cache_file());
    if c.is_empty() {
        fail(1, "cdc: cache empty");
    }
    let sub = sub.map(|s| s.into_vec()).unwrap_or_default();
    out_lines(c.iter().filter(|p| sub.is_empty() || p.windows(sub.len()).any(|w| w == sub.as_slice())).map(|p| {
        let mut s = show(p);
        if !os(p).is_dir() {
            s.extend_from_slice(b"  [missing]");
        }
        s
    }));
    std::process::exit(0);
}

const HIST_DEFAULT: usize = 20;

/// The n of `cdc -H [n]`: a positive whole number, else the default with a warning that says what to type instead.
fn hist_count(arg: Option<&OsStr>) -> usize {
    let Some(a) = arg else { return HIST_DEFAULT };
    match a.to_str().and_then(|s| s.parse::<usize>().ok()) {
        Some(n) if n > 0 => n,
        _ => {
            let shown = String::from_utf8_lossy(&show(a.as_bytes())).into_owned(); // escaped, like every path (S5)
            eprintln!(
                "cdc: -H takes a count: '{shown}' is not a positive number; showing the last {HIST_DEFAULT} \
                 (e.g. cdc -H 50)"
            );
            HIST_DEFAULT
        }
    }
}

/// `cdc -H [n]` raw: `<mark>\t<epoch s>\t<path shown>`; the glue formats the local time.
pub fn hist(n: Option<OsString>) -> ! {
    let h = lines(&hist_file());
    if h.is_empty() {
        fail(1, "cdc: no history");
    }
    let n = hist_count(n.as_deref());
    if n < h.len() {
        // stderr: `cdc -H | grep` stays clean; the glue prints the list after this, so it reads as a header
        eprintln!("cdc: the last {n} of {} history entries (cdc -H <n>: the last n)", h.len());
    }
    let cur = env("CDC_TS").map(|c| c.into_vec());
    out_lines(h[h.len() - n.min(h.len())..].iter().map(|l| {
        let (ts, p) = split_tab(l);
        let mark = if cur.as_deref() == Some(ts) { b'>' } else { b' ' };
        let mut o = vec![mark, b'\t'];
        // digits only: the field goes to the terminal, and a line of the file may not be ours (S5)
        o.extend_from_slice((ts_num(ts) / 1_000_000).to_string().as_bytes());
        o.push(b'\t');
        o.extend(show(p));
        o
    }));
    std::process::exit(0);
}

/// fzf candidates: history newest first, then the cache; existing directories only, each once.
pub fn pick() -> ! {
    let mut seen = HashSet::new();
    let h = lines(&hist_file());
    let hist = h.iter().rev().map(|l| split_tab(l).1.to_vec());
    let all: Vec<Vec<u8>> =
        hist.chain(lines(&cache_file())).filter(|p| seen.insert(p.clone()) && os(p).is_dir()).collect();
    out_lines(all);
    std::process::exit(0);
}

/// `complete <words after cdc, the last being the word under the cursor>`: names, one per line; exit 3 asks the
/// glue to complete directory paths instead (the first positional word looks like a path: it may be <from>).
pub fn complete(words: Vec<OsString>) -> ! {
    let (cur, before) = match words.split_last() {
        Some((c, b)) => (c.as_bytes().to_vec(), b),
        None => (Vec::new(), &[][..]),
    };
    if cur.first() == Some(&b'-') {
        out_lines(OPTIONS.iter().filter(|o| o.as_bytes().starts_with(&cur)).map(|o| o.as_bytes().to_vec()));
        std::process::exit(0);
    }
    let mut root = default_root();
    let mut pos = 0;
    let mut from = None;
    for w in before {
        match w.as_bytes() {
            b"-g" => root = git_root().unwrap_or_else(pwd),
            b if b.first() == Some(&b'-') => {}
            _ => {
                pos += 1;
                from = Some(w.clone());
            }
        }
    }
    if pos == 0 && matches!(cur.first(), Some(b'/' | b'.' | b'~')) {
        std::process::exit(3);
    }
    if let Some(f) = from {
        let b = f.as_bytes();
        let f = if b == b"~" || b.starts_with(b"~/") {
            let mut h = home().into_os_string().into_vec();
            h.extend_from_slice(&b[1..]);
            OsString::from_vec(h)
        } else {
            f
        };
        root = PathBuf::from(f);
    }
    let Some(root) = dir_arg(root.as_os_str()) else { std::process::exit(0) };
    let mut seen = HashSet::new();
    let names: Vec<Vec<u8>> = if cur.is_empty() {
        let c = lines(&cache_file());
        let mut pre = root.as_os_str().as_bytes().to_vec();
        if pre.last() != Some(&b'/') {
            pre.push(b'/');
        }
        c.iter()
            .filter(|l| l.starts_with(&pre))
            .map(|l| basename(l).to_vec())
            .filter(|n| seen.insert(n.clone()))
            .collect()
    } else {
        let ign = ignores();
        let r = rules_env(&ign, &root);
        let hits =
            walk::walk(&root, &Matcher::prefix(cur), &r, &walk::Opts { threads: 0, quiet: true, verbose: false });
        hits.iter()
            .map(|(_, p)| basename(p.as_os_str().as_bytes()).to_vec())
            .filter(|n| seen.insert(n.clone()))
            .take(200)
            .collect()
    };
    out_lines(names);
    std::process::exit(0);
}

pub fn print_ignores() -> ! {
    out_lines(ignores());
    std::process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(tag: &str) -> PathBuf {
        let t = std::env::temp_dir().join(format!("cdc-core-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&t);
        std::fs::create_dir_all(&t).unwrap();
        t
    }

    #[test]
    fn cache_cap_and_order() {
        let t = tmp("cache");
        let c = t.join("dirs");
        let old: Vec<Vec<u8>> = (1..=5100).map(|i| format!("/old/{i}").into_bytes()).collect();
        std::fs::write(&c, join_lines(old.iter().map(|l| l.as_slice()))).unwrap();
        cache_add(&c, &[b"/new".to_vec(), b"/old/7".to_vec()]);
        let l = lines(&c);
        assert_eq!((l.len(), &l[0][..], &l[1][..]), (CACHE_MAX, &b"/new"[..], &b"/old/7"[..]));
        assert_eq!(l.iter().filter(|x| x.as_slice() == b"/old/7").count(), 1);
        assert_eq!(std::fs::metadata(&c).unwrap().mode() & 0o777, 0o600);
        cache_del(&c, &[b"/new".to_vec()]);
        assert_eq!(lines(&c)[0], b"/old/7");
        std::fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn hist_dedup_trim_private() {
        let t = tmp("hist");
        let h = t.join("sub/hist");
        hist_add(&h, b"/a");
        hist_add(&h, b"/a"); // consecutive duplicate
        assert_eq!(lines(&h).len(), 1);
        assert_eq!(std::fs::metadata(&h).unwrap().mode() & 0o777, 0o600);
        let fill: Vec<Vec<u8>> = (1..HIST_MAX).map(|i| format!("{i}\t/h/{i}").into_bytes()).collect();
        std::fs::write(&h, join_lines(fill.iter().map(|l| l.as_slice()))).unwrap();
        hist_add(&h, b"/a");
        assert_eq!(lines(&h).len(), HIST_MAX); // at the cap: kept
        hist_add(&h, b"/b");
        let l = lines(&h);
        assert_eq!((l.len(), split_tab(l.last().unwrap()).1), (HIST_KEEP, &b"/b"[..]));
        std::fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn git_top_through_symlink() {
        let t = tmp("gitlink");
        std::fs::create_dir_all(t.join("real/repo/sub")).unwrap();
        std::os::unix::fs::symlink(t.join("real"), t.join("link")).unwrap();
        let top = std::fs::canonicalize(t.join("real/repo")).unwrap(); // what git prints
        assert_eq!(logical_ancestor(&t.join("link/repo/sub"), &top), t.join("link/repo"));
        // cwd reached through a link into the repo: no ancestor is the top level, the physical path stays
        std::os::unix::fs::symlink(t.join("real/repo/sub"), t.join("sublink")).unwrap();
        assert_eq!(logical_ancestor(&t.join("sublink"), &top), top);
        std::fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn logical_paths() {
        let b = Path::new("/home/u/x");
        assert_eq!(normalize(b, Path::new("..")), Path::new("/home/u"));
        assert_eq!(normalize(b, Path::new("a/./b/")), Path::new("/home/u/x/a/b"));
        assert_eq!(normalize(b, Path::new("/../..")), Path::new("/"));
    }

    #[test]
    fn cached_below_root() {
        let c = vec![b"/r/a/folder.1".to_vec(), b"/r/folderly".to_vec(), b"/rx/folder".to_vec(), b"/folder".to_vec()];
        let m = Matcher::stem(b"folder".to_vec());
        assert_eq!(cached_below(&c, Path::new("/r"), &m), vec![b"/r/a/folder.1".to_vec()]);
        assert_eq!(cached_below(&c, Path::new("/"), &m).len(), 3); // root "/" is a prefix of everything
    }

    #[test]
    fn walk_records() {
        let t = tmp("walks");
        let f = t.join("walks");
        for i in 0..WALKS_MAX + 5 {
            walk_record(&f, Path::new(&format!("/r{i}")), b"x", i as u64);
        }
        walk_record(&f, Path::new("/r\tt"), b"x", 10_000); // tab in the root: fine, the root is last
        walk_record(&f, Path::new("/r\tt"), b"x", 20_000); // same (name, root): replaces, newest first
        walk_record(&f, Path::new("/r"), b"a\tb", 1); // tab in the name: not recorded
        let l = lines(&f);
        assert_eq!((l.len(), &l[0][..]), (WALKS_MAX, &b"20000\tx\t/r\tt"[..]));
        assert_eq!(std::fs::metadata(&f).unwrap().mode() & 0o777, 0o600);
        let (now, day) = (100_000, Some(86_400));
        let recs = vec![b"90000\tsrc\t/h".to_vec(), b"99000\tsrc\t/h/a/b".to_vec(), b"1\tlib\t/".to_vec()];
        let c = |root: &str, name: &[u8], ttl| covered_since(&recs, Path::new(root), name, now, ttl);
        assert_eq!(c("/h", b"src", day), Some(90_000));
        assert_eq!(c("/h/a/b/c", b"src", day), Some(99_000)); // newest covering record
        assert_eq!(c("/hx", b"src", day), None); // a sibling root, not below /h
        assert_eq!(c("/h", b"lib", day), None); // expired
        assert_eq!(c("/h", b"lib", None), Some(1)); // CDC_TTL=0: never expires
        assert_eq!(c("/h", b"doc", None), None);
        std::fs::remove_dir_all(&t).unwrap();
    }

    #[test]
    fn hist_count_takes_positive_numbers_only() {
        assert_eq!(hist_count(None), HIST_DEFAULT);
        assert_eq!(hist_count(Some(OsStr::new("5"))), 5);
        for bad in ["Drop Box", "0", "-3", "1.5", ""] {
            assert_eq!(hist_count(Some(OsStr::new(bad))), HIST_DEFAULT, "{bad}");
        }
    }

    #[test]
    fn shown_quoted() {
        assert_eq!(show(b"/a b"), b"/a b");
        assert_eq!(show(b"/e.\x1b]0;x\x07"), b"$'/e.\\E]0;x\\a'");
        assert_eq!(show(b"/q'\x01"), b"$'/q\\'\\001'");
    }

    #[test]
    fn primary_group_not_trusted() {
        assert_eq!(trusted_groups(&[100, 27, 1001, 100], &[100, 100]), vec![27, 1001]); // getgroups may list it
        assert_eq!(trusted_groups(&[1000], &[1000, 50]), Vec::<u32>::new());
        let me = [unsafe { getgid() }, unsafe { getegid() }];
        assert!(!my_groups().iter().any(|g| me.contains(g)));
    }

    #[test]
    fn switches() {
        // env() already maps "" to None
        assert!(!on(None));
        assert!(!on(Some("0".into())));
        assert!(on(Some("1".into())) && on(Some("yes".into())) && on(Some("00".into())));
    }
}
