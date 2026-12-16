# Session verification without a process-owned transcript

`agent.verify_session` also accepts an unbound terminal: `target.terminal_id`
and `preconditions.runtime_epoch` are required; conversation and binding
preconditions must both be absent. The source advertises this operation using
`chat_binding.unavailable.remedies[{kind:"verify_session"}]` (control). Clients
may enable the chat toggle by this remedy, independent of the agent name;
the toggle then says that a click identifies the session. A terminal with a
launch (`Terminal.launch`, present until the session is bound) keeps its
toggle for the launch: it switches between the launch and the terminal, and
the client does not offer the check there.
While the session is `awaiting_first_prompt`, the same remedy list also carries
`first_prompt` (a new session has no record until its first message, sent in
the terminal) and `install_integration` when the agent has one.

The check runs when the user asks for it, and once by itself for an agent
Yahui started (`agent.launch`) that the launch's first message did not bind
(below): when a message the launch typed (`launch.send`) has had its turn
(the terminal's status `working` since, then `idle` or `done`; or `done`), a
read shows the agent's empty input box and the terminal is still
`awaiting_first_prompt`, the source runs the same check under a command of
its own (no command record; the result is in the binding). A refused check,
or one that bound nothing, is not run again for that launch and leaves
`verify_session` among the remedies. A terminal Yahui did not start is never
checked by itself. The source captures the current
foreground process identity before any keys, types the agent's status command
only into an empty input box, reads the session panel, and checks that the same
runtime epoch and process remain before binding the exact session named by that
panel. A full session ID and an existing transcript are required. No daemon's
loaded thread list, newest transcript, working directory, or inherited pane ID
is a proof of which thread a TUI displays.

## The launch's first message

Before that check, a launch binds its terminal by its first message, with
nothing typed, for an agent whose adapter can look its records up so (Codex:
its background server writes the session's record when the first turn
starts, within about a second of the message). The source knows the agent's
process (ID and start time), the directory it runs in, when the launch line
was typed and the text `launch.send` typed. While the launch waits for that
message's record (each read of the launch's terminal), it asks the adapter
for the sessions whose records began after the launch line was typed, in
that directory, with exactly that text (white space around it aside) as
their first user message. Exactly one, still the only one two seconds
after the message was sent, and a fresh proof that the same process is
still the terminal's agent and holds no session: the terminal is bound to
it, while the first turn runs (internal proof `launch_prompt`); the launch
ends in that change. More than one, or none by the end of the turn (or 30
seconds after the message): the check above, at the end of the turn.

This is an inference, not a proof: no record names the terminal or the
process. Wrong guesses: another client of the same server starting a
session in the same directory with the same first message within the same
seconds makes two candidates, and the check decides. Two seconds: another
client's identical message sent just before this one can be recorded first
and be found alone for a moment; by then both are recorded (each within
about 0.4 to 0.8 seconds of its message). A single wrong candidate needs
the launched agent's own message not to be recorded within two seconds of
being sent while another identical one was.

## Bindings the process does not hold

A binding by the panel alone (internal proof `session_panel`) or by the
launch's first message (`launch_prompt`) stays on its session while the
same process runs. After that it is an ordinary binding: `prompt.submit`
(including `force`), `agent.interrupt`, `request.answer` and the other
intents are admitted and delivered exactly as for any bound terminal, with
the usual fresh process proof at admission. The panel is not opened before
an input.

What is not detected: a session switch inside the TUI (`/new`, `/resume`, or a
new session started by the agent itself). Until the user runs the check again,
messages sent from the chat go into the session the TUI shows now, while the
chat still shows the verified one. A different foreground process, a stale
runtime, or a process that ended ends the binding as usual.

Such a binding is kept in the source's state directory
(`unheld-bindings.json`: terminal ID, agent kind, process ID and start
time, session ID, proof). After a restart of the source it is restored, with
its proof, when the probe finds the same process as that terminal's agent
and the session's transcript still exists, with the same conversation ID
and binding token; otherwise it is dropped. No agent configuration is changed and the agent's server is not
restarted.

The native client displays the existing `not_verified.reason` values: a panel
that did not appear (`panel_not_seen`), an incomplete ID (`session_unreadable`,
with a suggestion to widen the terminal), or an unconfirmed process/record
(`no_match`). These are distinct from a refused operation's error message.
