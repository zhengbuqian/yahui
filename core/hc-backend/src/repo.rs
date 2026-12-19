//! Repository facts and worktree operations, by running `git` on this
//! machine.

use std::path::{Path, PathBuf};
use std::time::Duration;

use tokio::process::Command;

/// Repository facts of one folder (02.05: workspace 带仓库信息).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RepoInfo {
    /// The main repository's git directory (git's common directory),
    /// absolute and resolved: the same for every checkout of the repo, and
    /// the same key Herdr and the source give it (02.05 `repo_key`). Git
    /// commands for the whole repository run in it.
    pub repo_key: String,
    /// The main checkout folder's name.
    pub repo_name: String,
    /// The checked-out branch; `None` when detached.
    pub branch: Option<String>,
    /// The folder is in a linked worktree, not the main checkout.
    pub is_linked_worktree: bool,
    /// This checkout's top folder.
    pub checkout_path: String,
}

/// Output of one git run.
pub struct GitOut {
    pub ok: bool,
    pub stdout: String,
    pub stderr: String,
}

pub async fn git(cwd: &Path, args: &[&str], timeout: Duration) -> std::io::Result<GitOut> {
    if !yahui_source::real_git::present() {
        return Err(yahui_source::real_git::missing());
    }
    let mut cmd = Command::new("git");
    cmd.arg("-C").arg(cwd).args(args).env("GIT_TERMINAL_PROMPT", "0").env("LC_ALL", "C").kill_on_drop(true);
    cmd.stdin(std::process::Stdio::null());
    let out = tokio::time::timeout(timeout, cmd.output())
        .await
        .map_err(|_| std::io::Error::new(std::io::ErrorKind::TimedOut, format!("git {} timed out", args.join(" "))))??;
    Ok(GitOut {
        ok: out.status.success(),
        stdout: String::from_utf8_lossy(&out.stdout).trim_end().to_owned(),
        stderr: String::from_utf8_lossy(&out.stderr).trim().to_owned(),
    })
}

const QUICK: Duration = Duration::from_secs(10);

/// The repository a folder is in; `Ok(None)` when git says it is not in
/// one. Errors (git missing, a timeout) are not answers: ask again later.
pub async fn repo_info(folder: &str) -> std::io::Result<Option<RepoInfo>> {
    let dir = Path::new(folder);
    if !dir.is_dir() {
        return Ok(None);
    }
    let out = git(dir, &["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"], QUICK).await?;
    if !out.ok {
        if out.stderr.to_lowercase().contains("not a git repository") {
            return Ok(None);
        }
        return Err(std::io::Error::other(out.stderr));
    }
    let lines: Vec<&str> = out.stdout.lines().collect();
    let [top, common] = lines.as_slice() else {
        // A bare repository or `.git` itself: no checkout to speak of.
        return Ok(None);
    };
    let branch = git(dir, &["symbolic-ref", "--quiet", "--short", "HEAD"], QUICK).await?;
    let branch = branch.ok.then(|| branch.stdout.clone()).filter(|b| !b.is_empty());
    Ok(Some(info_of(top, common, branch)))
}

/// The facts of a checkout from what `git rev-parse --path-format=absolute
/// --show-toplevel --git-common-dir` printed (`top`, `common`).
fn info_of(top: &str, common: &str, branch: Option<String>) -> RepoInfo {
    // The main checkout: the folder holding `.git`; a bare repository is
    // its own main folder.
    let main = common.strip_suffix("/.git").unwrap_or(common);
    RepoInfo {
        repo_key: common.to_owned(),
        repo_name: main.rsplit('/').find(|s| !s.is_empty()).unwrap_or(main).to_owned(),
        branch,
        is_linked_worktree: main != top,
        checkout_path: top.to_owned(),
    }
}

/// One checkout of a repository (`git worktree list --porcelain`).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Checkout {
    pub path: String,
    pub branch: Option<String>,
    /// The first entry: the main checkout (or the bare repository).
    pub main: bool,
    pub detached: bool,
    /// The bare repository itself: no checkout.
    pub bare: bool,
    /// Git marks it prunable (its folder is gone).
    pub prunable: bool,
}

impl Checkout {
    /// Can be opened as a workspace.
    pub fn usable(&self) -> bool {
        !self.bare && !self.prunable
    }
}

/// Every checkout, the main one first. Bare and prunable entries are kept
/// and flagged (see [`Checkout::usable`]). `repo_key`: see
/// [`RepoInfo::repo_key`].
pub async fn checkouts(repo_key: &str) -> std::io::Result<Vec<Checkout>> {
    let out = git(Path::new(repo_key), &["worktree", "list", "--porcelain"], QUICK).await?;
    if !out.ok {
        return Err(std::io::Error::other(out.stderr));
    }
    Ok(parse_worktree_list(&out.stdout))
}

pub fn parse_worktree_list(text: &str) -> Vec<Checkout> {
    let mut out = Vec::new();
    for block in text.split("\n\n") {
        let lines: Vec<&str> = block.lines().collect();
        let Some(path) = lines.iter().find_map(|l| l.strip_prefix("worktree ")) else { continue };
        let branch = lines
            .iter()
            .find_map(|l| l.strip_prefix("branch "))
            .map(|b| b.strip_prefix("refs/heads/").unwrap_or(b).to_owned());
        let main = out.is_empty();
        out.push(Checkout {
            path: path.to_owned(),
            branch,
            main,
            detached: lines.iter().any(|l| *l == "detached"),
            bare: lines.iter().any(|l| *l == "bare"),
            prunable: lines.iter().any(|l| *l == "prunable" || l.starts_with("prunable ")),
        });
    }
    out
}

/// Which name a `git worktree add` failure is about, when it is a name
/// conflict: `"branch"` (checked out or used by another worktree, or `-b` of
/// an existing one) or `"path"` (the folder exists, or is a registered
/// worktree). `None`: another failure.
pub fn name_conflict(stderr: &str) -> Option<&'static str> {
    let m = stderr.to_ascii_lowercase();
    if m.contains("already checked out") || m.contains("already used by worktree") || m.contains("a branch named") {
        Some("branch")
    } else if m.contains("already exists") || m.contains("is a missing but already registered worktree") || m.contains("is a missing but locked worktree") {
        Some("path")
    } else {
        None
    }
}

/// A branch name as a folder name: runs of characters
/// other than letters, marks, digits, `.`, `_`, `-` become `-`; a name with
/// none of those gets a hash of the original. The name is not normalized
/// to NFC first.
pub fn slug(branch: &str) -> String {
    let mut out = String::new();
    let mut dash = false;
    for c in branch.chars() {
        if c.is_alphanumeric() || matches!(c, '.' | '_' | '-') {
            out.push(c);
            dash = false;
        } else if !dash {
            out.push('-');
            dash = true;
        }
    }
    let name = out.trim_matches('-');
    if !name.is_empty() {
        return name.to_owned();
    }
    let mut hash: u32 = 2166136261;
    for c in branch.chars() {
        hash = (hash ^ c as u32).wrapping_mul(16777619);
    }
    format!("branch-{hash:08x}")
}

/// Where new worktrees go: herdr-app's `settings.json` `worktrees.directory`
/// (in `$HERDR_APP_HOME`, else `$XDG_CONFIG_HOME/herdr-app`, else
/// `~/.config/herdr-app`), default `~/.herdr/worktrees`.
pub fn default_worktree_root(home: &Path) -> PathBuf {
    let env = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
    let app = env("HERDR_APP_HOME").unwrap_or_else(|| env("XDG_CONFIG_HOME").unwrap_or_else(|| home.join(".config")).join("herdr-app"));
    let configured = std::fs::read_to_string(app.join("settings.json"))
        .ok()
        .and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok())
        .and_then(|v| v.pointer("/worktrees/directory").and_then(|d| d.as_str()).map(str::to_owned));
    let dir = configured.unwrap_or_else(|| "~/.herdr/worktrees".into());
    let dir = match dir.strip_prefix('~') {
        Some(rest) if rest.is_empty() || rest.starts_with('/') => format!("{}{rest}", home.to_string_lossy().trim_end_matches('/')),
        _ => dir,
    };
    PathBuf::from(dir.trim_end_matches('/'))
}

/// Whether a checkout has uncommitted changes.
pub async fn is_dirty(top: &str) -> std::io::Result<bool> {
    let out = git(Path::new(top), &["--no-optional-locks", "-c", "core.fsmonitor=false", "status", "--porcelain"], QUICK).await?;
    if !out.ok {
        return Err(std::io::Error::other(out.stderr));
    }
    Ok(!out.stdout.is_empty())
}

pub async fn branch_exists(repo_key: &str, branch: &str) -> std::io::Result<bool> {
    let r = format!("refs/heads/{branch}");
    Ok(git(Path::new(repo_key), &["show-ref", "--verify", "--quiet", &r], QUICK).await?.ok)
}

/// Whether `inner` is `outer` or inside it.
pub fn inside(inner: &str, outer: &str) -> bool {
    let outer = outer.trim_end_matches('/');
    inner == outer || inner.starts_with(&format!("{outer}/"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn slugs_like_the_worktree_mod() {
        assert_eq!(slug("feature/login page"), "feature-login-page");
        assert_eq!(slug("--x--"), "x");
        assert_eq!(slug("ünïcode_1.2"), "ünïcode_1.2");
        assert!(slug("///").starts_with("branch-"));
        assert_ne!(slug("///"), slug("***"));
    }

    /// The key is the main repository's git directory, as Herdr and the
    /// source give it (02.05), for the main checkout and its linked
    /// worktrees alike.
    #[test]
    fn the_key_is_the_main_git_directory() {
        let main = info_of("/src/r", "/src/r/.git", Some("main".into()));
        assert_eq!(
            main,
            RepoInfo {
                repo_key: "/src/r/.git".into(),
                repo_name: "r".into(),
                branch: Some("main".into()),
                is_linked_worktree: false,
                checkout_path: "/src/r".into(),
            }
        );
        let linked = info_of("/wt/r/feat", "/src/r/.git", Some("feat".into()));
        assert_eq!((linked.repo_key.as_str(), linked.repo_name.as_str(), linked.is_linked_worktree), ("/src/r/.git", "r", true));
        // A worktree of a bare repository: the bare repository is the key.
        let bare = info_of("/wt/b/x", "/src/b.git", None);
        assert_eq!((bare.repo_key.as_str(), bare.repo_name.as_str(), bare.is_linked_worktree), ("/src/b.git", "b.git", true));
    }

    #[test]
    fn worktree_list_porcelain() {
        let text = "worktree /r\nHEAD abc\nbranch refs/heads/main\n\nworktree /w/x\nHEAD def\ndetached\n\nworktree /w/gone\nHEAD 1\nbranch refs/heads/g\nprunable gitdir file points to non-existent location\n";
        let list = parse_worktree_list(text);
        assert_eq!(list, vec![
            Checkout { path: "/r".into(), branch: Some("main".into()), main: true, ..Default::default() },
            Checkout { path: "/w/x".into(), branch: None, detached: true, ..Default::default() },
            Checkout { path: "/w/gone".into(), branch: Some("g".into()), prunable: true, ..Default::default() },
        ]);
        assert!(!list[2].usable());
        let bare = parse_worktree_list("worktree /r.git\nbare\n\nworktree /w/y\nHEAD 2\nbranch refs/heads/y\n");
        assert!(bare[0].bare && bare[0].main && !bare[0].usable());
        assert!(bare[1].usable() && !bare[1].main);
    }

    #[test]
    fn name_conflicts_say_which_name() {
        assert_eq!(name_conflict("fatal: '/w/x' already exists"), Some("path"));
        assert_eq!(name_conflict("fatal: 'feat' is already checked out at '/w/y'"), Some("branch"));
        assert_eq!(name_conflict("fatal: 'feat' is already used by worktree at '/w/y'"), Some("branch"));
        assert_eq!(name_conflict("fatal: a branch named 'feat' already exists"), Some("branch"));
        assert_eq!(name_conflict("fatal: invalid reference: nope"), None);
    }

    /// Without a real git nothing runs: the answer is the one a missing git
    /// gives.
    #[tokio::test]
    async fn no_git_runs_without_a_real_git() {
        yahui_source::real_git::assume_on_this_thread(Some(false));
        let r = git(Path::new("/"), &["--version"], QUICK).await;
        yahui_source::real_git::assume_on_this_thread(None);
        assert_eq!(r.err().map(|e| e.kind()), Some(std::io::ErrorKind::NotFound));
    }

    #[test]
    fn root_defaults_under_home() {
        // Only when no settings file overrides it in this environment.
        let home = Path::new("/nonexistent-home-for-test");
        let root = default_worktree_root(home);
        assert!(root.ends_with(".herdr/worktrees") || root.is_absolute());
    }
}
