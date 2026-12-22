# Design: session handoff (between machines, and between sessions)

> **This is a decision record, not a user guide.** It is dense on purpose: it
> exists so that future changes know what they would be overturning. For how the
> kit behaves day to day, read [FLOWS.md](FLOWS.md). For setup, the README.

    Status:            Implemented
    Last revised:      2026-08-12
    Verified against:  Claude Code 2.1.222
    Supersedes:        (none)

Assumes the observed behaviour in [INTERNALS.md](INTERNALS.md), chiefly the three-identity
model (O1) and the append-only transcript. Read that first if this is your entry point; the
decisions those observations forced live in [DESIGN-naming.md](DESIGN-naming.md).

**This record is half converted, deliberately.** D1 to D5 are numbered, which is the convention
the other records in both kits follow. The decisions in the narrative sections above them are
not numbered yet, because they are embedded in prose rather than listed: three sit under one
heading, and two of the bold leads are status markers rather than decisions, so pulling them out
is a restructure and not a renumbering. Numbers are assigned as decisions are settled and never
reused, so those will take **D6 onwards** even though they appear earlier in the file.

## The problem

Moving work between machines is manual today. The 2026-07-26 Linux→Mac move (the
prototype for this design) took: hand-picking transcript files, tar-ing them with a
hand-written WIP note, renaming files back to `<session-id>.jsonl` on the target,
checking for collisions, and installing them under the right project dir. Two lessons
from that run:

1. **Titles die in transit.** Descriptive names lived only in the export filenames;
   the import had to rename files to raw UUIDs (required for resume), so the titles
   survived only in a hand-written table inside the WIP note.
2. **A handoff is more than transcripts.** The useful bundle was transcripts + a WIP
   backlog + a held diff: state that belongs to no repo. The WIP note turned out to be
   the most valuable file in the bundle.

## Second use case: same-machine session split (drift guardrail)

A handoff is also the right move when a session's context has expanded way past its
topic, drifted to something else entirely, or started absorbing unrelated questions.
Instead of renaming the session (right only when the same work evolved), the fix is to
**split**: auto-draft a HANDOFF.md from the current session's state (open threads,
decisions made, artifacts touched), export it, and start a fresh session seeded with it.
The old session keeps its honest title; the new topic gets a lean context instead of
inheriting an overgrown one. Same-machine splits are handoff-lite: no transcripts in the
bundle, just the note (the old transcript stays put and resumable).

The naming feature's drift detector (DESIGN-naming.md) is the trigger: on drift it
offers a three-way fork: *rename* (work evolved), *split* (topic changed), or *wrong
session* (the user opened the wrong tab and asked something unrelated). Only **split**
reaches this doc. The wrong-session case produces no bundle at all: nothing has evolved
and nothing needs carrying over, so the remedy is an early warning, not a handoff.
Wiring: detector pings → user picks → `/session-kit:handoff` drafts the note, for split only.

### Same-machine splits do not produce a bundle

Designed 2026-08-05. A same-machine split writes a **plain folder**, read once by the
fresh session, and no tarball is involved.

Ask what the bundle format actually buys: checksums, collision detection, a source
hostname. Every one of those exists because files crossed a gap between machines. On one
machine nothing crosses a gap (the old transcript never moves and stays resumable), so
the packaging is ceremony around a file that stays put.

That splits the feature along a real seam rather than an arbitrary one:

| | Carrier | Why |
|---|---|---|
| Cross-machine | `session-handoff-<date>.tar.gz` + manifest | files move; integrity and collisions matter |
| Same-machine | a folder holding the note | nothing moves; only the context transfers |

**Archive the folder, do not delete it.** The note is the most valuable artefact in a
handoff (lesson 2 above), and it is the only written record of *why* the split happened.
Deleting it buys a few kilobytes and cannot be undone; moving it out of the way gets the
same tidiness while keeping the evidence. Whatever performs the move must run **after**
the session that wrote it has finished; a session tidying up its own working files
mid-flight is how you lose them.

### Verifying the handoff: the note declares its own assertions

The tempting design (have a verifier quiz the fresh session and compare against the
original) fails whichever ground truth you pick:

- **Against the note**: the note is in the new session's context, so it passes always.
  That is a receipt, not verification.
- **Against the original transcript**: the note is *deliberately* lossy, so the verifier
  flags the new session for not knowing things that were never meant to transfer.

The sharpest failure is **retracted knowledge**. A good note records only the endpoints;
the transcript holds the endpoints *and* everything abandoned on the way. Worse, a
discarded approach is usually discussed at length and then dropped in one sentence, so it
is the *more* strongly represented of the two. A verifier grading against the transcript
would mark the fresh session wrong for giving the correct answer. (This design session is
the example: a sidecar was adopted and dropped, the tab was called unreachable and then
proved reachable, the renamer was scoped three different ways.)

So invert it: **the original session writes the note and, alongside it, the specific
claims a reader must be able to restate.** The verifier checks those and nothing else. No
fuzzy comparison against a whole transcript, so no false failures from abandoned
branches; and not trivially passable, because assertions can target things the note
states once and briefly. The session that did the work is also far better placed than any
grader to know which three facts are load-bearing.

**Point it at the note, not at the new session, and run it early.** On one machine the
original session is still sitting there, resumable, so a failed check does not mean
"keep the folder", it means "the note is inadequate and you can fix it right now". That
signal is only available in the same-machine case, precisely because nothing was torn
down. Used as a deletion gate it is a lot of machinery for a question whose safe default
is "keep the file"; used as a note-quality check it runs while the fix is still cheap.

### After a split, the old session becomes a record, not a workspace

A split that leaves the old session still working the same topic is not a split; it is a
fork, and you end up with two divergent contexts on one piece of work.

But two different things can be asked of the old session, and only one should be guarded:

- **Continuing the handed-over work**: redirect. That is what moved.
- **Recalling what happened before the split**: answer normally. The old session is the
  only place the *argument* survives; the note carries the conclusion.

A guard that blocked both would destroy the reason to keep the old session at all.

**Soft guard, not refusal.** Deciding "is this question about the handed-over topic" is
the same unproven content-matching as drift detection. A false positive on an injected
hint costs a sentence of noise; a false positive on a hard refusal blocks legitimate work
and leaves the user arguing with a hook. Same uncertain signal, very different blast
radius.

Mechanism: a `UserPromptSubmit` / `SessionStart` hook injecting `additionalContext`. Both
events were confirmed present in the extension's own settings schema before anything was
built on them.

**This is where a kit-owned state file is justified**: the opposite of the naming
decision, for a specific reason. The name sidecar was dropped because Claude Code already
stores names and reads them, so ours would have been a second source of truth. "This
session handed topic X to session Y on this date" is something Claude Code has no concept
of and no store for: nothing to duplicate, nothing to conflict with. It must also survive
restarts, which rules out the pid-file.

Two requirements, or it becomes a trap:

- **A release.** One obvious step to remove the guard, for when the work belongs back in
  the original session after all. A guard you cannot turn off turns a stale marker into a
  permanently half-crippled session.
- **A destination.** The redirect must name where the work went, which means the split
  records the link in both directions when it happens rather than reconstructing it later.

Same-machine only. Across machines the original session is usually not present to guard.

**The link is recorded pending, then completed by a claim** (built 2026-08-09). The
design above says the split records the link in both directions "when it happens",
but at split time the destination session does not exist yet, so there is no id to
record. Resolution: `split.sh` writes the old session's marker with `to: null` and a
`from` file inside the folder; the fresh session's first act is `claim.sh <folder>`,
which fills in both directions with real ids. Until a claim happens the guard still
works, it just says "a fresh session that has not claimed it yet" instead of naming
one. The claim step is also where the note's self-declared assertions get checked:
by the claiming agent, semantically, while the old session is still alive to fix an
inadequate note. One active handoff per session: a second split overwrites the first;
modelling multiple simultaneous outbound topics was considered and skipped.

**A session can receive several handoffs, so `<id>.claimed` is append-only** (changed
2026-11-27). Outbound is one per session, but inbound is not limited: one session claimed two
folders in a week. `claim.sh` first wrote `<id>.claimed` with `>`, so the second claim replaced
the first and the file named only the latest source. A reader of that file alone concluded the
earlier handoff had never arrived, although the sender's `.handed` marker said `to` was this
session. The file is now one JSON line per claim, and `release.sh` removes only the line whose
`from` is the split being released, deleting the file once none is left. `session-guard.sh`
only tests that the file exists, so it behaves as before. A file in the old single-object
layout is read the same way. To list everything a session received, either read its
`.claimed` or find the `*.handed` markers whose `to` is its id; the two agree.

## Interoperability: the premise behind D1 and D2

**Verified 2026-08-09.** Format cousins exist: Codex CLI keeps JSONL session
transcripts under `~/.codex/sessions/`, Gemini CLI keeps JSON checkpoints under
`~/.gemini/tmp/`, and the SKILL.md format this kit's skills use is an open standard adopted
across those tools.

This is an observation about other tools, not about Claude Code, so it stays here with the two
decisions it supports rather than moving to [INTERNALS.md](INTERNALS.md), which is scoped to
Claude Code. Neither consequence changes this kit's scope.

## D1. Keep the seam, build no adapters

Settled 2026-08-09. Everything Claude-Code-specific already lives behind `core/`; a
`~/.codex` adapter could plug in there someday. Until a concrete target exists, handoff reads
and writes Claude Code sessions only.

## D2. The note is the portable layer

Settled 2026-08-09. `HANDOFF.md` is plain markdown any agent can ingest; the transcripts are
the Claude-native payload. Keep that separation: never let the note's usefulness depend on the
transcripts beside it.

## Bundle format: one bundle, one manifest

**Shipped.** `handoff/export.sh` writes this layout; `handoff/import.sh` reads it.

```
session-handoff-<date>.tar.gz
├── manifest.json      # the piece the first sketch lacked
├── sessions/<session-id>.jsonl   # original UUID filenames, no rename dance
├── notes/HANDOFF.md   # freeform WIP/backlog note (template provided, never generated)
└── files/…            # optional loose artifacts (diffs, patches)
```

`manifest.json` per session: `id`, **`title`**, `cwd`, `first_ts`, `last_ts`, `lines`,
`sha256`. Per bundle: `format`, `created`, `host`, `kit_verified_for`, the note path, and
the session and file lists. One difference from the original sketch: the source machine is
recorded once per bundle rather than on every session entry.

### Checksums are guarded twice (added 2026-08-10)

The original helper fell back from `sha256sum` to `shasum` and could not report
absence: on a machine with neither tool it emitted blank digests, and a similarly
bare importer would verify blank against blank and accept a damaged bundle. Two
guards close this, and both are needed:

- **Presence**: export and import refuse up front when neither tool exists.
- **Value**: every computed digest must be 64 hex characters or the script stops.
  This also catches a tool that exists but fails mid-run, which the presence check
  cannot see.

One trap is load-bearing: the digest must be computed in a plain assignment
(`sha=$(_ho_sha256 f)`), never inline in another command's arguments. In argument
position bash discards the substitution's exit status even under `set -e`, so a
failing helper would be silently ignored; that is precisely how the original bug
survived. Tests pin all of it: a missing tool (empty PATH), a misbehaving tool (a
stub that prints nothing), and the error messages, so a different failure cannot
pass them for the wrong reason.

## Pieces

**Shipped**, all three: `handoff/export.sh`, `handoff/import.sh`, and the `/session-kit:handoff` skill.

1. **`handoff/export.sh <session-ref>… [files…]`**: resolve refs via `core/` (title
   substring or id), validate each transcript (valid JSON tail), write manifest,
   bundle. Refuses to run if a ref is ambiguous. The bundle is mode 0600 in
   `~/.claude/session-handoffs/exports/` (mode 0700) unless `-o` names a directory:
   it is raw transcripts, and the cwd it used to land in is usually a repo.
2. **`handoff/import.sh <bundle>`**: verify checksums; refuse on session-id collision
   with a *different* file (byte-identical = skip silently); install under the current
   machine's project dir; append each session's manifest `title` as a `custom-title`
   line in its transcript (DESIGN-naming.md) so the name survives the move and appears
   in the target machine's session picker; print the HANDOFF.md note.
3. **Skill `/session-kit:handoff`**, an interactive wrapper: pick sessions, draft the HANDOFF.md from
   the current session's state, run export, tell the user where the bundle is.

## Non-goals

- No transport. The bundle is a file; the user moves it (scp, Downloads, whatever).
- No merging of sessions. Import installs them as-is, separate. (A merge tool was
  considered and rejected during the prototype: auto-compaction makes a merged
  transcript lossy anyway, and synthetic parent-chains are fragile.)
- No cwd rewriting. Imported sessions keep their original `cwd` fields; resume
  continues in the target machine's directory, and that mismatch is accepted.

## What import brings across: the three decisions D3 to D5

All three were settled 2026-08-04, and each confirmed a leaning rather than reversing one.

## D3. Import places sessions in the current project dir

**The alternative was recreating the source's encoded-cwd directory.** That is truer to the
origin, and it loses: it lands sessions in a project dir that may not exist on the target,
where nothing surfaces them. Revisit only if the current behaviour pollutes pickers in
practice.

## D4. Import does not carry pending non-repo state

One kit per concern. The feedback tracker at `~/.local/share/claude-feedback/` stays the memory
kit's problem, and this kit does not reach into it.

## D5. Import is where titles get normalised, and a live session is not

Titles survive the move as `custom-title` transcript entries.
[DESIGN-naming.md](DESIGN-naming.md) D2 resolved the durable name to the transcript's own
`custom-title` line rather than a kit-owned sidecar, which settles lesson 1 above: import
appends each manifest `title` to the installed transcript, so descriptive names no longer live
only in export filenames or a hand-written table.

**This is strictly better than the sidecar it replaces**, because Claude Code reads
`custom-title` itself: an imported session shows its real name in the normal session picker,
not only in this kit's tooling. Imported sessions are also the safe case for writing it: no
process is attached, so there is no concurrent writer to interleave with. The VS Code *tab*
picks it up the next time that session is opened, which is O12.

**A live session is the wrong place.** Its auto-titler re-emits `ai-title` after every turn
(O4), so anything written there competes with a process that writes more often than we do. No
such race exists around an imported transcript with no process attached. If a bundle carries a
malformed or missing title, import is where it gets fixed.

Import is likewise the concrete caller that brings back the other-session write path deferred
in [DESIGN-naming.md](DESIGN-naming.md) D1: it knows exactly which sessions it just installed
and can assert against its own manifest, an independent source, unlike a caller that satisfies
a check from the same lookup it just performed.

## What would reopen this

Scoped to D1 to D5, since the rest of this record is not yet numbered.

- **D1, when a concrete second target exists.** The decision is explicitly "not yet", not
  "never": the seam behind `core/` is where an adapter would go. A real `~/.codex` use case is
  the trigger, not the mere existence of the format.
- **D2, if the note ever needed transcript context to be useful.** Its portability is the whole
  argument, and it holds only while the note stands alone.
- **D3, if placing sessions in the current project dir pollutes pickers in practice.** The
  record already names that as the condition, and the rejected alternative is written down.
- **D5, if a live session ever became a safe place to write a title.** It is excluded because
  O4 says the auto-titler re-emits after every turn. If that stopped, the race would stop with
  it and normalising on import would be a convenience rather than a requirement.

The premise above D1 and D2 is dated 2026-08-09 and has not been re-checked since. Other tools'
layouts are outside anything this kit tests, so treat it as the oldest claim here.

## Failure posture

Handoff fails toward keeping the evidence.

Nothing is deleted: a same-machine split archives its folder rather than removing it, because
the note is the only written record of why the split happened and a few kilobytes is a poor
trade against something unrecoverable. Cross-machine import verifies everything before writing
anything, so a bundle that fails any check leaves the target untouched rather than half
populated. The guard on a split session injects a hint rather than refusing, because the signal
is unproven content-matching and a false refusal blocks real work while a false hint costs a
sentence.

The one thing it cannot protect against is a note that is **inadequate**, which is why the
verification decision, still unnumbered in the narrative above, points the check at the note
itself and runs it while the original session is still resumable and the fix is still cheap.

## D6. SendMessage is a doorbell, never the carrier

Claude Code can deliver a message straight into another running session. The obvious question is
whether a handoff should travel that way instead of through a folder on disk. It should not, and
the reasons are structural rather than stylistic.

**No script here can reach it.** `SendMessage` is a tool the model invokes inside a turn, not a
command on `PATH`. `split.sh`, `claim.sh`, `release.sh` and all four hooks are shell processes with
no channel to the harness, so the only layer that could ever call it is a `SKILL.md`. A carrier the
kit's own code cannot write to is not a carrier.

**Its addressing is neither unique nor stable.** It addresses peers by the derived `documents-NN`
name. `INTERNALS.md` O6 records two concurrent sessions holding `documents-7c`, and the naming
record notes that a process restart regenerates the name regardless of who set it.

**It only reaches sessions that are running.** The handoff's main case is a session that does not
exist yet, which is the whole reason for the folder, `claim.sh` and the pickup hook.

**It is not present in every host.** Headless and scheduled runs may not have it, and the kit's
floor is bash plus `jq` (same reasoning as naming `claude plugin update` over `/plugin`).

So the folder stays the record, and `SendMessage` gets the one job the folder cannot do: telling a
session that is **already open** that a handoff is waiting, since the pickup hook only fires on a
session's first message. The message carries the folder path, never the note body, and grants
nothing on arrival: the receiver still reads the `.handed` record and claims from it. That is what
makes a misdelivered doorbell cost nothing, which in turn is what makes it safe to build on an
identifier we have recorded as ambiguous.

The addressing is still handled rather than trusted: peers resolve through
`~/.claude/sessions/<pid>.json` to a `sessionId` and then to a real title, so a collision is
detected and asked about instead of being a coin flip.

A second message, a status report back to the old session, is covered in D7.

**What would reopen this.** A stable, unique session address exposed by Claude Code. That removes
the second objection but not the first, third or fourth, so the folder would remain the record even
then.

## D7. A report back is optional, status only, and sent only when someone is waiting

A handoff can leave the old session waiting on the result: its note lists the work as an open
item, or a decision it made rests on what the new session builds. Letting the old session find out
only when it is next reopened can leave it blocked, or acting on a belief that is no longer true,
for as long as it sits idle. A short message back fixes that, and it is the second job
`SendMessage` is allowed here, after the doorbell in D6.

**It carries status, never the handoff.** The folder stays the record, so the message says what is
done, what is not, and what the old session can stop waiting on or must now do. The note body is
never sent. This keeps D6's reason intact: a message that is lost, delayed or misdelivered costs a
late update, not lost work.

**It is sent only when someone is waiting.** A session that is not blocked on the result gains
nothing from a ping, and an unprompted message into a busy session is an interruption. So the
trigger is the old session's own state (an open item, a changed assumption), not the fact that the
work finished.

**The user approves the target by title, as for the doorbell.** The old session's id sits in the
handoff folder's `from` file and resolves to a real title, so the target is confirmed against
something the user recognises and not against the ambiguous `documents-NN` name.

**It grants nothing on arrival.** The old session treats the report as information, checks any
claim it will rely on, and never takes it as the user's approval or as a change to its permissions.
A session in another permission mode may hold the message for its user, so delivery is not proof
that it was read.

**What would reopen this.** A way for the kit to know that the old session is blocked, so the
trigger would not depend on the sender reading the old session's note.

## D8. A claimed session is offered a title, and nothing is renamed without the user

A session that claims a handoff starts with a name taken from its first message, which is a
pickup prompt and says little about the work it was handed. The topic of the handoff is the best
available seed for a better one, and the moment the claim finishes is when the agent has the topic
in front of it.

**The cue comes from `claim.sh`, not from the skill alone.** Naming is a skill, and no script can
invoke a skill, so the script cannot rename anything and should not try. What it can do is end its
output with a short block that gives the session's current name and the handoff topic and asks for
the `suggest-rename` skill. A line in the skill text alone would depend on the agent remembering
it, which is the failure `hooks/session-drift.sh` records as issue #20. A cue printed where the
agent is already reading does not.

**It asks for options and applies nothing.** `suggest-rename` never renames, and `rename-session`
applies only a title the user picked. The cue repeats that, so "automatic" means the options appear
without being asked for, not that the name changes.

**The topic is data.** It comes from the old session's `.handed` marker, which the old session
wrote. The script cuts it to one line and 200 characters and quotes it, and the instruction around
it is fixed text, so a topic cannot add lines or instructions of its own. When the marker is gone
(already released) the cue still appears, without a topic.

**Only the split claim is covered.** Cross-machine import has its own title handling (D5), and the
cue does not touch it.

**What would reopen this.** A way for a script to start a skill. Then the cue could become the
action itself, with the same rule that the user picks the title.
