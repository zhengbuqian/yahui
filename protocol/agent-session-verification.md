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

On an agent's background server with a server path (the source attached as
a client, [03.03 §2.1](../docs/03-agents/03.03-message-representation.md)),
the check is rarely needed: most terminals are bound by the server's
evidence, and every keyed send from Yahui confirms or corrects the binding
(below). It stays offered, by the same remedy, for a terminal that is still
unbound: `identity_ambiguous` (two or more candidates) and
`awaiting_first_prompt` (no candidate yet). A bound terminal does not offer
it for these reasons. Without a server path everything in this document
applies as written.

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
panel. A full session ID is required, and an existing transcript; on a
server path, when the terminal's agent process is a client of the connected
server, the server reporting that ID as a main thread (a read of the thread)
stands in for the transcript, since a thread before its first message has
none. No daemon's
loaded thread list, newest transcript, working directory, or inherited pane ID
is on its own a proof of which thread a TUI displays; the server evidence
below combines them with the process, the screen and Yahui's own keys.

## The launch's first message

Before that check, a launch binds its terminal by its first message, with
nothing typed beyond it. On a server path the message itself is the proof:
the source notes the time around the submit key of `launch.send`, and when
exactly one thread turns active in that window and its newest turn holds
exactly the typed text, the terminal is bound to that thread (internal proof
`keystroke`), within about a third of a second, while the first turn runs.
Two candidates, or none by 0.3 s after the submit call returned: the check above, at the end of the
turn.

Without a server path the source looks the message up in the records, for
an agent whose adapter can look its records up so (Codex:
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

A first message typed in the terminal (no `launch.send`) is looked up the
same way after its turn: while the launch has sent nothing and the terminal
is unbound, each turn the agent ends (the terminal's status working, then
idle or done; or done anew) is followed by one lookup with any first user
message instead of a given text, from the launch (an agent started by hand:
from its process's start). Sessions another terminal is bound to are left
out, and so, where the agent's process is a client of a connected server,
are threads that server has not loaded. Exactly one and the same fresh
process proof: bound (`launch_prompt`). None or more than one: nothing is
bound and nothing is typed (no check); the next turn looks again.

This is an inference, not a proof: no record names the terminal or the
process. Wrong guesses: another client of the same server starting a
session in the same directory with the same first message within the same
seconds makes two candidates, and the check decides. Two seconds: another
client's identical message sent just before this one can be recorded first
and be found alone for a moment; by then both are recorded (each within
about 0.4 to 0.8 seconds of its message). A single wrong candidate needs
the launched agent's own message not to be recorded within two seconds of
being sent while another identical one was. After a turn typed in the
terminal there is no text to compare: a single wrong candidate needs
another client's session begun in the same directory since the launch,
with a user message and on no other terminal, while the launched agent's
own session has no record yet (its record is written when its first turn
starts, so by the end of that turn it has one).

## Bindings the process does not hold

A binding of a terminal whose process holds no record rests on one of these
internal proofs: `session_panel` (the check), `launch_prompt` (the launch's
first message in the records, sent through the launch or typed in the
terminal), and on a server path `argv_resume`,
`keystroke`, `fork`, `server_start` and `switch` ([03.03
§2.1](../docs/03-agents/03.03-message-representation.md) says when each
binds and what happens when an inferred one is wrong). After that it is an
ordinary binding: `prompt.submit` (including `force`), `agent.interrupt`,
`request.answer` and the other intents are admitted and delivered exactly
as for any bound terminal, with the usual fresh process proof at admission.
The panel is not opened before an input.

On a server path every keyed send from Yahui (`prompt.submit`, `force`
included, and `launch.send`) is followed by the keystroke match: one thread
turned active around the submit key and its newest turn holds exactly the
typed text. A match naming the bound thread confirms the binding; a match
naming another thread rebinds the terminal to it (new conversation ID and
binding token, as after a check); no match, or two, leaves the binding as
it was. A session switch inside the TUI (`/new`, `/fork`, `/resume`) is
followed when it is attributed to exactly one terminal: the server's event
for it, one TUI of that server in the thread's directory (for a resume, the
one whose screen shows that thread), and that terminal's screen agrees. The
terminal is then bound to the new thread (`fork` or `switch`). A switch that
cannot be attributed moves nothing.

What is not detected: without a server path, a session switch inside the TUI
(`/new`, `/resume`, or a new session started by the agent itself); on a
server path, a switch that cannot be attributed, and a switch made while the
connection to the server was down. Until the next keyed send from Yahui (on
a server path) or the next check, messages sent from the chat go into the
session the TUI shows now, while the chat still shows the bound one. A
different foreground process, a stale runtime, or a process that ended ends
the binding as usual.

Such a binding is kept in the source's state directory
(`unheld-bindings.json`: terminal ID, agent kind, process ID and start
time, session ID, proof). After a restart of the source it is restored, with
its proof, when the probe finds the same process as that terminal's agent
and the session's transcript still exists, with the same conversation ID
and binding token; otherwise it is dropped (a thread bound before its first
message has no transcript yet: the server's evidence or another check places
it again). No
agent configuration is changed and the agent's server is not restarted.

The native client displays the existing `not_verified.reason` values: a panel
that did not appear (`panel_not_seen`), an incomplete ID (`session_unreadable`,
with a suggestion to widen the terminal), or an unconfirmed process/record
(`no_match`). These are distinct from a refused operation's error message.
