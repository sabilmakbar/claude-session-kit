---
name: suggest-rename
description: Suggest up to 3 brief, sentence-style titles for the current Claude Code session by reading its transcript, and apply nothing. Use when the user asks for rename ideas, a session name suggestion, says the title is stale, or says "rename this" without giving a title. Also checks a title the user wrote against the naming rules. The rename-session skill applies the option the user approves.
---

# Suggest a session title

You read the session, write up to 3 title options, and stop. You never rename.
The `rename-session` skill applies a title once the user approves one.

## 1. Read the arc

```bash
. "$HOME/.claude/session-kit/core/sessions.sh"
tr=$(cs_transcript_path "$CLAUDE_CODE_SESSION_ID")
cs_resolve_name "$CLAUDE_CODE_SESSION_ID"      # the name it has now
```

> **If that path does not exist**, this kit's libraries are not installed. The plugin ships
> this skill; `install.sh` ships what the skill runs. Say so plainly and name the fix:
> `install.sh` from the kit checkout, then a new session. Do not work around it.

For the current session you already have the conversation in context — use it, and
read the transcript only to recover earlier parts that have been compacted away.

## 2. Title rules

**Name the arc, not either endpoint.** This is the whole job, and both ends are
traps. The existing `ai-title` is pinned to the opening message and never updates,
so it describes only where the session started. Naming it after the last hour is the
same mistake reversed — a session covering a machine setup, a release, a sync
redesign and two new repos is not "session-kit-project-structure" just because that
came up most recently. Cover the span of work.

Then:

- **Sentence-style, not a slug.** This is the rule most often broken — earlier
  versions of this skill broke it — so check the output against it before presenting
  anything.

  - Capitalise the first word. Use spaces between words.
  - Never slugify the title itself: if the whole thing is joined by `-` or `_`, it
    is an identifier, not a title.
  - A colon is the natural separator for scope and detail: `Scope: what happened`.
  - **Keep real names exactly as they are spelled.** Repos, packages, commands and
    files are proper nouns — `relo-calculator`, `claude-session-kit`, `jq`, `macOS`
    — and must never be "de-slugified" into prose. The rule is about the sentence
    around them, not about the names themselves.

  | Write this | Not this |
  |---|---|
  | `Check relo-calculator deployment readiness` | `check-relo-calculator-deploy` |
  | `Memory & session toolkits: Mac setup, sync redesign` | `memory-session-toolkit-buildout` |
  | `Session naming: title storage internals` | `session-kit-naming-investigation` |
  | `Recreate codebase with anonymized data` | `recreate_codebase_anon` |

  The first row is a real auto-generated title from this machine, and it is the
  model to follow: a sentence, with the repo name left intact inside it. `/rename`
  accepts free text and imposes no format, so the slug habit comes from us, not the
  tool.
- **Front-load what distinguishes it.** Tabs shrink as more are opened, so the
  visible width is small and unpredictable — never assume a character budget. Put the
  words that tell sessions apart first, so the title still reads at any truncation
  point. The full string survives in the session list and in search.
- Keep it under 200 characters and on a single line.

## 3. Write the options

Give up to 3 options. Each must differ in substance, not in wording:

1. **Whole arc.** Covers the full span of work.
2. **Distinguishing topic first.** Same scope, with the words that tell this
   session apart from the user's other sessions at the front.
3. **Current thread.** What the session is doing now. Use it when the work has moved
   on and the user may prefer the present focus.

If the arc is narrow, two of these collapse into one. Give fewer options. Never
pad to reach 3.

Show each option on its own line, numbered, with half a line on what it favors.
Check every option against §2 before you show it.

## 4. When the user gives a title

Treat it as the starting point, not as an order to apply.

- If it breaks a §2 rule, say which rule and offer a corrected version.
- If it passes, give one line of pros and cons (for example "reads well, but the
  distinguishing word comes late") and let the user decide.

## 5. Stop here

Apply nothing. Tell the user:

- to say which option to use (its number, or their own edit), and `rename-session`
  will apply it;
- they can ask you to tune any option first ("shorter", "lead with X").

The options live in this conversation only. After a compaction, recover them from
the transcript before the user picks one.
