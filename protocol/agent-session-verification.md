# Session verification without a process-owned transcript

`agent.verify_session` also accepts an unbound terminal: `target.terminal_id`
and `preconditions.runtime_epoch` are required; conversation and binding
preconditions must both be absent. The source advertises this operation using
`chat_binding.unavailable.remedies[{kind:"verify_session"}]` (control). Clients
may enable the chat toggle by this remedy, independent of the agent name.
While the session is `awaiting_first_prompt`, the same remedy list also carries
`first_prompt` (a new session has no record until its first message, sent in
the terminal) and `install_integration` when the agent has one.

The check runs only when the user asks for it. The source captures the current
foreground process identity before any keys, types the agent's status command
only into an empty input box, reads the session panel, and checks that the same
runtime epoch and process remain before binding the exact session named by that
panel. A full session ID and an existing transcript are required. No daemon's
loaded thread list, newest transcript, working directory, or inherited pane ID
is a proof of which thread a TUI displays.

A panel-only binding uses internal proof `session_panel` and stays on the
verified session while the same process runs. After that it is an ordinary
binding: `prompt.submit` (including `force`), `agent.interrupt`,
`request.answer` and the other intents are admitted and delivered exactly as
for any bound terminal, with the usual fresh process proof at admission. The
panel is not opened again before an input.

What is not detected: a session switch inside the TUI (`/new`, `/resume`, or a
new session started by the agent itself). Until the user runs the check again,
messages sent from the chat go into the session the TUI shows now, while the
chat still shows the verified one. A different foreground process, a stale
runtime, or a process that ended ends the binding as usual.

A panel-only binding is kept in the source's state directory
(`panel-bindings.json`: terminal ID, agent kind, process ID and start time,
session ID). After a restart of the source it is restored when the probe finds
the same process as that terminal's agent and the session's transcript still
exists, with the same conversation ID and binding token; otherwise it is
dropped. No agent configuration is changed and the agent's server is not
restarted.

The native client displays the existing `not_verified.reason` values: a panel
that did not appear (`panel_not_seen`), an incomplete ID (`session_unreadable`,
with a suggestion to widen the terminal), or an unconfirmed process/record
(`no_match`). These are distinct from a refused operation's error message.
