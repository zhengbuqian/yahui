//! `pane.move` on Herdr (02.06 "Herdr 上的组合"). Herdr itself
//! places a moved pane only right of or below a pane of another tab, or
//! into a tab or a new tab; the other drops are composed from its commands:
//!
//! | Destination | Herdr commands |
//! | --- | --- |
//! | other tab, right / down | `pane.move` beside the pane |
//! | other tab, left / up | `pane.move` right of / below it, `pane.swap` of the two |
//! | own tab, right / down | `layout.export`, `pane.move` into a new tab, `pane.move` back beside the pane |
//! | own tab, left / up | as the row above to right of / below, then `pane.swap` |
//! | own tab, the target's sibling to its other side | `layout.export`, `pane.swap` of the two |
//!
//! The tree read first (Herdr's layout is a binary tree of splits,
//! src/layout.rs `Node`, exported node for node) decides the own-tab
//! moves: when the pane and the target are the two leaves of one split
//! along the drop's axis, the pane already on the asked side is its home
//! (nothing more is sent), and on the other side the two swap places (the
//! split keeps its ratio). That swap is the whole command: when it does not
//! happen nothing has moved, and the command fails with the swap's own
//! error, without `details.placed`.
//!
//! What the sequences rest on (upstream src/app/api/panes.rs
//! `handle_pane_move` and `handle_pane_swap`, src/layout.rs): a move inside
//! one workspace keeps the pane ID, a move to another workspace gives it a
//! new one (the result's `pane`); a move beside X splits X's cell in half
//! with the moved pane second; `pane.swap` exchanges two leaves and keeps
//! shape and ratios, so after it the pane is first in that half; a tab its
//! last pane leaves is closed (`closed_tab_id`); a zoomed tab is neither
//! left nor entered (`zoomed_tab`). Moves pass `focus: false`, but
//! `pane.swap` focuses its source pane and makes its tab Herdr's active tab.
//!
//! A step after the first that does not happen leaves the pane where the
//! step before put it; the new-tab sequences then move it back into its tab
//! (Herdr places it). The command fails with `layout_conflict` and
//! `details.placed` ([`crate::mapping::placed`]). A step that was sent but
//! not answered may have happened: the command ends with `outcome_unknown`
//! and sends nothing more. Herdr's events and the re-read after every
//! command bring the catalog to where the pane is.

use herdr_client::wire::api::schema::{
    LayoutNode, PaneMoveDestination, PaneMoveReason, PaneMoveResult, PaneSwapParams,
    PaneSwapReason, PaneSwapResult, SessionSnapshot, SplitDirection,
};
use herdr_client::ApiClient;
use yahui_protocol::command::{ManagementResult as R, PaneDestination, PaneMove, PaneMoved};
use yahui_protocol::{ApiError, ApiErrorCode, Retry};

use super::{pane, tab, ws};
use crate::mapping::{
    invalid_input, map_transport_error, move_side, partial_move, placed, target_stale,
};

/// The Herdr calls `pane.move` makes: [`ApiClient`] in the gateway, a
/// scripted Herdr in the tests.
pub(crate) trait PaneCalls {
    /// `pane.move` with `focus: false`.
    async fn pane_move(
        &self,
        pane_id: &str,
        to: PaneMoveDestination,
    ) -> Result<PaneMoveResult, herdr_client::ApiError>;
    /// `pane.swap` of two named panes; `pane_id` is the source.
    async fn pane_swap(
        &self,
        pane_id: &str,
        with: &str,
    ) -> Result<PaneSwapResult, herdr_client::ApiError>;
    /// `layout.export` of a tab: its tree.
    async fn layout(&self, tab_id: &str) -> Result<LayoutNode, herdr_client::ApiError>;
}

impl PaneCalls for ApiClient {
    async fn pane_move(
        &self,
        pane_id: &str,
        to: PaneMoveDestination,
    ) -> Result<PaneMoveResult, herdr_client::ApiError> {
        ApiClient::pane_move(self, pane_id, to, false).await
    }

    async fn pane_swap(
        &self,
        pane_id: &str,
        with: &str,
    ) -> Result<PaneSwapResult, herdr_client::ApiError> {
        ApiClient::pane_swap(
            self,
            PaneSwapParams {
                pane_id: None,
                direction: None,
                source_pane_id: Some(pane_id.to_owned()),
                target_pane_id: Some(with.to_owned()),
            },
        )
        .await
    }

    async fn layout(&self, tab_id: &str) -> Result<LayoutNode, herdr_client::ApiError> {
        Ok(self.layout_export(Some(tab_id), None).await?.root)
    }
}

/// A step that did not do its part.
enum Failed {
    /// Herdr refused or answered with an error, or the request never left:
    /// the session is as the step before left it.
    Known(ApiError),
    /// Sent without an answer: Herdr may have carried it out.
    Unknown(ApiError),
}

impl Failed {
    fn from_call(e: &herdr_client::ApiError) -> Self {
        let e = map_transport_error(e);
        if e.code == ApiErrorCode::OutcomeUnknown {
            Failed::Unknown(e)
        } else {
            Failed::Known(e)
        }
    }

    fn error(self) -> ApiError {
        match self {
            Failed::Known(e) | Failed::Unknown(e) => e,
        }
    }
}

fn step_move(r: Result<PaneMoveResult, herdr_client::ApiError>) -> Result<PaneMoveResult, Failed> {
    let r = r.map_err(|e| Failed::from_call(&e))?;
    if r.changed {
        return Ok(r);
    }
    Err(Failed::Known(match r.reason {
        Some(PaneMoveReason::ZoomedTab) => ApiError::new(
            ApiErrorCode::LayoutConflict,
            "a tab involved is zoomed; Herdr does not move panes into or out of a zoomed tab",
            Retry::AfterResync,
        ),
        // The snapshot said otherwise: the pane was moved in between.
        Some(PaneMoveReason::SameTab) => ApiError::new(
            ApiErrorCode::LayoutConflict,
            "the pane is already in that tab",
            Retry::AfterResync,
        ),
        None => ApiError::new(
            ApiErrorCode::LayoutConflict,
            "Herdr did not move the pane",
            Retry::AfterResync,
        ),
    }))
}

fn step_swap(r: Result<PaneSwapResult, herdr_client::ApiError>) -> Result<(), Failed> {
    let r = r.map_err(|e| Failed::from_call(&e))?;
    match (r.changed, r.reason) {
        (true, _) => Ok(()),
        (false, Some(PaneSwapReason::NotFound)) => {
            Err(Failed::Known(target_stale("Herdr did not swap the panes: one is gone")))
        }
        (false, Some(PaneSwapReason::CrossTab)) => Err(Failed::Known(ApiError::new(
            ApiErrorCode::LayoutConflict,
            "Herdr did not swap the panes: they are no longer in one tab",
            Retry::AfterResync,
        ))),
        (false, _) => Err(Failed::Known(ApiError::new(
            ApiErrorCode::LayoutConflict,
            "Herdr did not swap the panes",
            Retry::AfterResync,
        ))),
    }
}

fn moved(pane_id: impl Into<String>) -> R {
    R::PaneMoved(PaneMoved {
        pane_id: pane_id.into().into(),
    })
}

fn beside(tab_id: &str, pane_id: &str, split: &SplitDirection) -> PaneMoveDestination {
    PaneMoveDestination::Tab {
        tab_id: tab_id.to_owned(),
        target_pane_id: Some(pane_id.to_owned()),
        split: split.clone(),
        ratio: None,
    }
}

/// When `pane` and `target` are the two children of one split along `split`,
/// both leaves: whether `pane` is the first of the two.
fn sibling_order(node: &LayoutNode, target: &str, pane: &str, split: &SplitDirection) -> Option<bool> {
    let LayoutNode::Split {
        direction,
        first,
        second,
        ..
    } = node
    else {
        return None;
    };
    let leaf = |n: &LayoutNode| match n {
        LayoutNode::Pane { pane: p } => p.pane_id.clone(),
        LayoutNode::Split { .. } => None,
    };
    if direction == split {
        match (leaf(first).as_deref(), leaf(second).as_deref()) {
            (Some(a), Some(b)) if a == pane && b == target => return Some(true),
            (Some(a), Some(b)) if a == target && b == pane => return Some(false),
            _ => {}
        }
    }
    sibling_order(first, target, pane, split).or_else(|| sibling_order(second, target, pane, split))
}

/// One `pane.move` that Herdr places itself.
async fn direct<A: PaneCalls>(api: &A, pane_id: &str, to: PaneMoveDestination) -> Result<R, ApiError> {
    let r = step_move(api.pane_move(pane_id, to).await).map_err(Failed::error)?;
    Ok(moved(r.pane.pane_id))
}

/// The swap that puts a pane right of / below `target` on its other side.
/// It failing leaves the pane where it is.
async fn swap_to_first<A: PaneCalls>(
    api: &A,
    pane_id: &str,
    target: &str,
    split: &SplitDirection,
) -> Result<(), ApiError> {
    match step_swap(api.pane_swap(pane_id, target).await) {
        Ok(()) => Ok(()),
        Err(Failed::Known(e)) => {
            let at = match split {
                SplitDirection::Right => placed::RIGHT,
                SplitDirection::Down => placed::DOWN,
            };
            Err(partial_move(at, &e))
        }
        Err(Failed::Unknown(e)) => Err(ApiError {
            message: format!(
                "the pane was moved beside the target pane; whether Herdr swapped the two is unknown: {}",
                e.message
            ),
            ..e
        }),
    }
}

/// Runs `pane.move` (native IDs). `s` is a snapshot taken just before.
pub(crate) async fn run<A: PaneCalls>(
    api: &A,
    s: &SessionSnapshot,
    c: PaneMove,
) -> Result<R, ApiError> {
    let src = pane(s, c.pane_id.as_str())?;
    let (tab_id, beside_pane_id, direction) = match &c.destination {
        PaneDestination::Tab {
            tab_id,
            beside_pane_id,
            direction,
        } => (tab_id.as_str(), beside_pane_id, direction),
        PaneDestination::NewTab { new_tab_in } => {
            ws(s, new_tab_in.as_str())?;
            let to = PaneMoveDestination::NewTab {
                workspace_id: Some(new_tab_in.as_str().to_owned()),
                label: None,
            };
            return direct(api, &src.pane_id, to).await;
        }
        PaneDestination::NewWorkspace { new_workspace } => {
            if !new_workspace {
                return Err(invalid_input("new_workspace must be true"));
            }
            let to = PaneMoveDestination::NewWorkspace {
                label: None,
                tab_label: None,
            };
            return direct(api, &src.pane_id, to).await;
        }
    };
    tab(s, tab_id)?;
    let (split, first) = match direction {
        Some(d) => move_side(d)?,
        None => (SplitDirection::Right, false),
    };
    let same_tab = src.tab_id == tab_id;
    let Some(b) = beside_pane_id else {
        if first {
            return Err(invalid_input("left and up need beside_pane_id"));
        }
        // Already in that tab: nothing to do.
        if same_tab {
            return Ok(moved(src.pane_id.clone()));
        }
        let to = PaneMoveDestination::Tab {
            tab_id: tab_id.to_owned(),
            target_pane_id: None,
            split,
            ratio: None,
        };
        return direct(api, &src.pane_id, to).await;
    };
    let target = pane(s, b.as_str())?;
    if target.tab_id != tab_id {
        return Err(invalid_input("beside_pane_id is not in the destination tab"));
    }
    if target.pane_id == src.pane_id {
        return Err(invalid_input("a pane cannot move beside itself"));
    }
    let target = target.pane_id.as_str();

    if !same_tab {
        let r = step_move(api.pane_move(&src.pane_id, beside(tab_id, target, &split)).await)
            .map_err(Failed::error)?;
        if first {
            swap_to_first(api, &r.pane.pane_id, target, &split).await?;
        }
        return Ok(moved(r.pane.pane_id));
    }

    // Own tab. The target's sibling leaf along the drop's axis: already on
    // that side (home), or the two swap places.
    let h = |e: herdr_client::ApiError| map_transport_error(&e);
    let tree = api.layout(tab_id).await.map_err(h)?;
    match sibling_order(&tree, target, &src.pane_id, &split) {
        Some(pane_first) if pane_first == first => return Ok(moved(src.pane_id.clone())),
        Some(_) => {
            step_swap(api.pane_swap(&src.pane_id, target).await).map_err(Failed::error)?;
            return Ok(moved(src.pane_id.clone()));
        }
        None => {}
    }
    // Otherwise out into a new tab of the workspace and back beside the target.
    let out = PaneMoveDestination::NewTab {
        workspace_id: Some(src.workspace_id.clone()),
        label: None,
    };
    let out = step_move(api.pane_move(&src.pane_id, out).await).map_err(Failed::error)?;
    let p = out.pane.pane_id;
    match step_move(api.pane_move(&p, beside(tab_id, target, &split)).await) {
        Ok(back) => {
            if back.closed_tab_id.as_deref() != Some(out.pane.tab_id.as_str()) {
                tracing::warn!(tab = %out.pane.tab_id, "the tab a composed pane.move made was not closed");
            }
            if first {
                swap_to_first(api, &back.pane.pane_id, target, &split).await?;
            }
            Ok(moved(back.pane.pane_id))
        }
        Err(Failed::Unknown(e)) => Err(ApiError {
            message: format!(
                "the pane was moved into a new tab; whether Herdr moved it back beside the target pane is unknown: {}",
                e.message
            ),
            ..e
        }),
        Err(Failed::Known(e)) => {
            let home = PaneMoveDestination::Tab {
                tab_id: tab_id.to_owned(),
                target_pane_id: None,
                split: SplitDirection::Right,
                ratio: None,
            };
            match step_move(api.pane_move(&p, home).await) {
                Ok(_) => Err(partial_move(placed::OWN_TAB, &e)),
                Err(Failed::Known(_)) => Err(partial_move(placed::NEW_TAB, &e)),
                Err(Failed::Unknown(u)) => Err(ApiError {
                    message: format!(
                        "the pane was moved into a new tab, Herdr did not move it back beside the target pane ({}), and whether it moved it into its tab is unknown: {}",
                        e.message, u.message
                    ),
                    ..u
                }),
            }
        }
    }
}

#[cfg(test)]
mod tests;
