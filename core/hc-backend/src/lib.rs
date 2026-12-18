//! The herdr-core backend of a Yahui source.
//!
//! On herdr-core (`hc`) a source is a peer of herdr-app on the same core
//! (docs/02-gateway/02.05-catalog.md "Source 与 herdr-app 并列"): it
//! subscribes to the core's events, reads and writes the `herdr-app` layout
//! document with compare-and-set, and keeps the `herdr.space`/`herdr.tab`
//! labels on terminals.
//!
//! - [`Backend`] ([`backend`]): the core session: socket discovery
//!   ([`paths`]), framed connection, event stream, document, reconnects.
//! - [`arrange()`] ([`arrange`]): the arrangement from document + terminals by
//!   the reconcile rules; pure.
//! - [`adopt`]: labeled terminals no pane shows, written into the document
//!   under their labels' space and tab.
//! - [`edit`]: the reconcile fold and every structural command as a pure
//!   document transformation; [`tree`]: the layout tree operations.
//! - [`Backend::execute`] ([`commands`]): the management commands of 02.06.
//! - [`repo`]: repository facts and worktrees via `git`.
//! - [`Backend::attach`] ([`attach`]): a viewer on one terminal.

pub mod adopt;
pub mod arrange;
pub mod attach;
pub mod backend;
pub mod commands;
pub mod document;
pub mod edit;
pub mod error;
pub use hc_client::paths;
pub mod repo;
pub mod terminals;
pub mod tree;

pub use arrange::{Arrangement, arrange};
pub use attach::{AttachItem, AttachOptions, Attachment, CloseReason, Display, Key, KeyName, Mods};
pub use backend::{Backend, Config, CoreIdentity, Snapshot};
pub use commands::capabilities;
pub use document::{DocKind, DocSnapshot, DocState};
pub use repo::RepoInfo;
