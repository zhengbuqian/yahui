//! Whether `git` on `PATH` is a real git.
//!
//! On macOS without the Command Line Tools or Xcode, `/usr/bin/git` is a
//! stub: running it makes the system show a dialog offering to install the
//! tools, at every run. Nothing here runs `git` because the user asked for
//! it, so no caller may run that stub. Before the first run the process
//! decides once, without running `git`: `git` is looked up on `PATH`; one
//! that is not `/usr/bin/git` is real; `/usr/bin/git` is real only when
//! `xcode-select -p` names a developer directory that holds `usr/bin/git`
//! (`xcode-select -p` shows no dialog). Without a real git every caller
//! behaves as when git is not installed. Other systems have no such stub:
//! there `git` is always run.

use std::cell::Cell;
use std::path::{Path, PathBuf};

/// The macOS stub that stands in for the developer tools' commands.
pub const MACOS_STUB: &str = "/usr/bin/git";

/// The decision from its facts. `resolved`: the `git` found on `PATH`,
/// symlinks resolved (`None`: none). `developer_dir`: what `xcode-select -p`
/// printed when it succeeded; asked only for the stub. `exists`: whether a
/// file exists.
pub fn decide(
    resolved: Option<&Path>,
    developer_dir: impl FnOnce() -> Option<PathBuf>,
    exists: impl Fn(&Path) -> bool,
) -> bool {
    match resolved {
        None => false,
        Some(p) if p != Path::new(MACOS_STUB) => true,
        Some(_) => developer_dir().is_some_and(|d| exists(&d.join("usr/bin/git"))),
    }
}

thread_local! {
    static ASSUMED: Cell<Option<bool>> = const { Cell::new(None) };
}

/// Whether a real `git` can be run, decided once per process.
pub fn present() -> bool {
    if let Some(v) = ASSUMED.with(Cell::get) {
        return v;
    }
    #[cfg(target_os = "macos")]
    {
        static DECIDED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        *DECIDED.get_or_init(decide_here)
    }
    #[cfg(not(target_os = "macos"))]
    {
        true
    }
}

/// Test only: [`present`] answers `v` on the calling thread (`None`: the
/// process's own decision again).
pub fn assume_on_this_thread(v: Option<bool>) {
    ASSUMED.with(|c| c.set(v));
}

/// What a caller gets instead of running git when there is no real git:
/// the same error as running a program that is not installed.
pub fn missing() -> std::io::Error {
    std::io::Error::from_raw_os_error(libc::ENOENT)
}

#[cfg(target_os = "macos")]
fn decide_here() -> bool {
    let resolved = on_path("git").map(|p| std::fs::canonicalize(&p).unwrap_or(p));
    decide(resolved.as_deref(), developer_dir, |p| p.is_file())
}

/// The first executable `name` in the `PATH` directories, as a program
/// started by name is found (no `PATH`: `/usr/bin:/bin`).
#[cfg(target_os = "macos")]
fn on_path(name: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let path = std::env::var_os("PATH").unwrap_or_else(|| "/usr/bin:/bin".into());
    std::env::split_paths(&path)
        .map(|d| d.join(name))
        .find(|p| std::fs::metadata(p).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0))
}

/// The selected developer directory; `None` when none is selected.
#[cfg(target_os = "macos")]
fn developer_dir() -> Option<PathBuf> {
    let out = std::process::Command::new("/usr/bin/xcode-select")
        .arg("-p")
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let dir = String::from_utf8(out.stdout).ok()?;
    let dir = dir.trim();
    (!dir.is_empty()).then(|| PathBuf::from(dir))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn not_asked() -> Option<PathBuf> {
        panic!("the developer directory is asked only for the stub")
    }

    const TOOLS: &str = "/Library/Developer/CommandLineTools";

    #[test]
    fn another_git_on_the_path_is_real() {
        assert!(decide(Some(Path::new("/opt/homebrew/bin/git")), not_asked, |_| false));
    }

    #[test]
    fn the_stub_is_real_with_the_tools() {
        let tools_git = Path::new(TOOLS).join("usr/bin/git");
        assert!(decide(Some(Path::new(MACOS_STUB)), || Some(TOOLS.into()), |p| p == tools_git));
    }

    #[test]
    fn the_stub_alone_is_not_real() {
        // No developer directory selected.
        assert!(!decide(Some(Path::new(MACOS_STUB)), || None, |_| true));
        // A directory is named (`DEVELOPER_DIR`, or tools since removed)
        // but holds no git.
        assert!(!decide(Some(Path::new(MACOS_STUB)), || Some(TOOLS.into()), |_| false));
    }

    #[test]
    fn no_git_on_the_path_is_not_real() {
        assert!(!decide(None, not_asked, |_| true));
    }

    #[test]
    fn an_assumed_answer_holds_on_its_thread_only() {
        assume_on_this_thread(Some(false));
        assert!(!present());
        let other = std::thread::spawn(|| ASSUMED.with(Cell::get)).join().unwrap();
        assume_on_this_thread(None);
        assert_eq!(other, None);
        assert_eq!(missing().kind(), std::io::ErrorKind::NotFound);
    }
}
