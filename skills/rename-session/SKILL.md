---
name: rename-session
description: Apply a session title the user has approved, or wrote themselves, to the current Claude Code session. Use after suggest-rename, or when the user gives an exact title to set. Renames the current session only. A bare "rename this" starts with the suggest-rename skill, never with a direct rename.
---

# Rename a session

You apply a title the user has chosen, the only way that works for that session. The
user should not have to know which storage layer is involved. You do not write
titles: the `suggest-rename` skill owns the naming rules and the options.

## 1. Get the title

- **The user approved a `suggest-rename` option** (by number, or with their own
  edit): apply that title. If the options are no longer in context after a
  compaction, recover them from the transcript.
- **The user gave an exact title:** apply that text as written.
- **Neither** (for example a bare "rename this"): do not rename. Run the
  `suggest-rename` skill, show its options, and wait for the user to pick one.

> **If the `suggest-rename` skill is not available**, say so plainly and stop. Do
> not write a title yourself: it would skip the naming rules. The fix is to update
> the plugin so both skills are installed.

Before you apply, check that the title is not empty, is a single line, and is under
200 characters.

> **If `$HOME/.claude/session-kit/naming/rename.sh` does not exist**, this kit's
> libraries are not installed. The plugin ships this skill; `install.sh` ships what
> the skill runs. Say so plainly and name the fix: `install.sh` from the kit checkout,
> then a new session. Do not work around it.

## 2. Apply it

Apply it directly. No paste, no follow-up step:

```bash
. "$HOME/.claude/session-kit/naming/rename.sh"
rename_apply "<title>"
```

There is no session-id parameter. **This renames the session you are in, and only
that one** — the scope is structural, not a check. Renaming other sessions comes
back with handoff import; see the decision record in `docs/DESIGN-naming.md`.

Then tell the user the tab updates when they close and reopen the session, not
immediately. That is expected — the tab reads its title when the panel opens — and
is not a sign anything failed. The name is live right away in the session picker
and in `cs_list`.

**Do not offer `/rename` as a follow-up.** The rename is complete. `/rename` also
writes the pid-file name, but that value is regenerated as `documents-NN` at every
process restart no matter who wrote it — it erased a `/rename`-set name within
hours on the machine this was designed on. Mentioning it turns a finished job into
a chore. Say it only if the user asks what `/rename` does differently.

If a user asks you to rename a *different* session, say plainly that the kit does
not do that yet and why — it is waiting on handoff import, not an oversight.

## Undo

Restoring a previous name is another append, never an edit:

```bash
. "$HOME/.claude/session-kit/naming/rename.sh"
rename_current_title            # what it is now — capture this BEFORE renaming
rename_apply "<old title>"      # append the old value back
```

Neither takes a session id. `rename_apply` reads its title from `$1`, so passing an
id first would append the **UUID** as the title — it is a valid single-line string
under 200 characters, so every check passes and nothing complains.

Never rewrite or hand-edit a transcript to remove a title.
