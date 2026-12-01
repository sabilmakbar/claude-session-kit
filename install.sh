#!/usr/bin/env bash
# install.sh — idempotent. Re-running is safe and is the upgrade path.
#
# Installs to the same shape claude-memory-kit uses: real directories under
# ~/.claude, referenced by absolute path. Nothing is symlinked, so the checkout
# can move or disappear without breaking an installed skill.
#
#   ~/.claude/session-kit/{core,naming}/   the libraries
#   ~/.claude/skills/rename-session/       the skill, with paths rewritten
#
# Usage: ./install.sh [--dry-run] [--uninstall]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
DEST_LIB="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/session-kit"
DEST_SKILL="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/skills/rename-session"
DEST_SKILL_NOTE="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/skills/session-note"
DEST_SKILL_HANDOFF="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/skills/handoff"

DRY=0; UNINSTALL=0
for arg in "$@"; do
    case "$arg" in
        --dry-run)   DRY=1 ;;
        --uninstall) UNINSTALL=1 ;;
        *) echo "install.sh: unknown option $arg" >&2; exit 2 ;;
    esac
done

run() { [ "$DRY" -eq 1 ] && { printf '  would: %s\n' "$*"; return 0; }; "$@"; }

# The bare skill copies an older version left in ~/.claude/skills, as name|dir pairs.
SKILL_PAIRS=("rename-session|$DEST_SKILL" "session-note|$DEST_SKILL_NOTE" "handoff|$DEST_SKILL_HANDOFF")

# kit_owns_skill <name> <dir> — is <dir>/SKILL.md one this kit wrote? Both halves must
# hold: frontmatter naming the skill exactly, and a source line naming a library under
# session-kit/. Either alone is too weak to delete on: a user's own skill can share the
# name, and any note that mentions this kit contains the string "session-kit". Every
# copy this kit ever shipped carries both, whether its paths were rewritten or not.
kit_owns_skill() {
    [ -f "$2/SKILL.md" ] || return 1
    awk -v n="name: $1" 'NR==1 { if ($0 != "---") exit; next }
        /^---$/ { exit } $0 == n { found=1 } END { exit !found }' "$2/SKILL.md" \
        && grep -qE 'session-kit/(core|naming|notes|handoff)/[a-z]+\.sh' "$2/SKILL.md"
}

# --- settings.json hook wiring ------------------------------------------------
#
# This kit wires its own hooks and removes them again, matching claude-memory-kit:
# two kits shipping two different installer contracts is worse than either choice
# on its own. settings.snippet.json is the single source of truth for both halves
# and for anyone who would rather paste the JSON by hand.
#
# Identity is the script basename tokenised out of the command AND the directory
# that basename sits in, never the exact command string. Exact matching duplicated
# a hook on five spellings (a knob prefix, an absolute path where the snippet
# writes $HOME, a missing 2>/dev/null, single quotes for double, extra spacing);
# basename alone was worse in both directions, because tool names collide: another
# tool shipping its own session-note.sh made us skip wiring ours (a silently dead
# kit) and then deleted THEIR hook on uninstall. So a hook is ours only when the
# basename is one we ship and its directory ends in session-kit/hooks.
#
# Three rules protect a file we share with every other tool: a command naming a
# script we do not own is never touched, a malformed command counts as NOT ours
# (removal tidies nobody else's mess), and a same-named hook belonging to someone
# else is left alone AND reported, because silence there looks like a bug in us.
SETTINGS="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/settings.json"
# Kit-specific backup name on purpose: claude-memory-kit backs the same file up to
# settings.json.bak, so a shared name means each kit's installer clobbers the
# other's copy. It lives beside settings.json rather than inside the kit tree
# because --uninstall removes that tree, which is exactly when a backup matters.
SETTINGS_BAK="$SETTINGS.session-kit.bak"
SNIPPET="$ROOT/settings.snippet.json"
[ -f "$SNIPPET" ] || SNIPPET="$DEST_LIB/settings.snippet.json"

# settings.json is the user's global config, shared with every other tool, so it
# gets three layers of protection rather than one:
#   1. it is written LAST, after everything else has installed and verified, so a
#      run that breaks earlier never reaches it at all;
#   2. the merged result is checked before it replaces the live file, so a bad
#      merge is discarded instead of saved;
#   3. if the script still dies after the write, this trap puts the previous
#      contents back from the .bak taken moments earlier.
SETTINGS_TOUCHED=0
SETTINGS_CREATED=0
rollback_settings() {
    local rc=$?
    [ "$rc" -eq 0 ] && return 0
    # A file we created ourselves is undone by removing it, not by restoring an
    # empty one: on a machine that had no settings.json, leaving a {} behind is
    # not the state the run started in.
    if [ "$SETTINGS_CREATED" -eq 1 ]; then
        rm -f "$SETTINGS" 2>/dev/null \
            && echo "install.sh: run failed, so the settings.json it created was removed again" >&2
        return 0
    fi
    [ "$SETTINGS_TOUCHED" -eq 1 ] || return 0
    [ -f "$SETTINGS_BAK" ] || return 0
    cp "$SETTINGS_BAK" "$SETTINGS" 2>/dev/null \
        && echo "install.sh: run failed, so settings.json was rolled back to its previous contents" >&2
    return 0
}
trap rollback_settings EXIT

# Tokens of a command: split on whitespace, then drop characters a path cannot
# contain, which strips the quotes it was written with instead of parsing them. A
# non-string command yields nothing, which is what makes malformed read as "not
# ours". Basenames are compared WHOLE, so mysession-note.sh is never ours either.
JQ_LIB='
def cmd_tokens:
    if type == "string"
    then [scan("[^\\s]+")] | map(gsub("[^A-Za-z0-9._/$~{}-]"; "")) | map(select(length > 0))
    else [] end;
def cmd_basenames: cmd_tokens | map(split("/") | last);
# Every managed basename this command references, split by whether the path is
# ours: refs($managed; true) is this kit, refs($managed; false) is someone else
# using the same filename. The directory test is the whole point, and it holds for
# a deployed tree, a custom prefix, and a checkout alike, since all three end
# .../session-kit/hooks.
def refs($managed; $mine):
    [ (.command | cmd_tokens)[] as $t
      | ($t | split("/") | last) as $b
      | ($t | split("/") | .[:-1] | join("/")) as $dir
      | select($managed | index($b))
      | select(($dir | endswith("session-kit/hooks")) == $mine)
      | $b ];
# Managed = the .sh basenames THIS kit ships in the snippet. Deriving it from the
# snippet keeps the list in exactly one place: adding a hook there is the only
# edit either half needs. The .sh filter drops shell noise ("null" from
# 2>/dev/null, "true", "||") that would otherwise match across unrelated hooks.
def managed_names: [.hooks[]?[]?.hooks[]?.command | cmd_basenames[] | select(endswith(".sh"))] | unique;
'

hooks_wire() {
    [ -f "$SNIPPET" ] || { echo "install.sh: no settings.snippet.json — skipping hook wiring" >&2; return 0; }
    if [ "$DRY" -eq 1 ]; then printf '  would: merge kit hooks into %s\n' "$SETTINGS"; return 0; fi
    mkdir -p "$(dirname "$SETTINGS")"
    if [ ! -f "$SETTINGS" ]; then echo '{}' >"$SETTINGS"; SETTINGS_CREATED=1; fi

    # Warn about hooks that use one of our filenames but live somewhere else. They
    # are another tool's, so they are neither counted as already-wired nor removed
    # later; saying so is the difference between a shared file and a surprise.
    local clash
    clash=$(jq -rs "$JQ_LIB"'
      .[0] as $live | .[1] as $snip
      | ($snip | managed_names) as $managed
      | [$live.hooks[]?[]?.hooks[]? | select((refs($managed; false) | length) > 0) | .command]
      | unique | .[]' "$SETTINGS" "$SNIPPET" 2>/dev/null) || clash=""
    # This warning is advisory, so a shape it cannot scan must not end the run. Its
    # stderr already went to /dev/null, so without the fallback `set -e` killed the
    # install here with jq's exit 5 and NOTHING printed at all. The merge below is
    # where an unusable file is supposed to be reported, and it says so in words.
    if [ -n "$clash" ]; then
        echo "  ! settings.json already has hooks named like ours, owned by something else:" >&2
        printf '      %s\n' "$clash" >&2
        echo "    left untouched; this kit only ever writes or removes .../session-kit/hooks/*" >&2
    fi

    # Staged NEXT TO settings.json, not in $TMPDIR: a rename within one directory is
    # atomic, while moving across filesystems is a copy that can be interrupted
    # partway and leave the config truncated.
    local tmp; tmp=$(mktemp "$SETTINGS.tmp.XXXXXX")
    # Merge against a SNAPSHOT, then check the live file still matches it before
    # renaming over the top. Claude Code and other installers write this file too,
    # and without the check a change landing mid-merge would be silently undone.
    local snap; snap=$(mktemp "$SETTINGS.snap.XXXXXX")
    cp "$SETTINGS" "$snap"
    # Dedup is PER HOOK, not per group: a group keyed on its first hook silently
    # drops any hook added to that group later, so upgrades would never land.
    jq -s "$JQ_LIB"'
      .[0] as $live | .[1] as $snip
      | ($snip | managed_names) as $managed
      | $live
      | .hooks = (reduce ($snip.hooks | keys[]) as $ev ((.hooks // {});
          (.[$ev] // []) as $existing
          | ([$existing[]?.hooks[]? | refs($managed; true)[]] | unique) as $have
          | ($snip.hooks[$ev]
             | map(.hooks |= map(select(
                 ([refs($managed; true)[] | select(. as $b | $have | index($b))] | length) == 0)))
             | map(select((.hooks | length) > 0))) as $new
          | .[$ev] = ($existing + $new)))
    ' "$snap" "$SNIPPET" >"$tmp" 2>/dev/null || {
        rm -f "$tmp" "$snap"
        echo "install.sh: the settings.json merge could not run, so your file was left alone" >&2
        return 1
    }

    # Check before replacing. Wiring only ever ADDS, so a result that is not valid
    # JSON, or that holds fewer hooks than we started with, means the merge went
    # wrong and the live file is better off untouched.
    local before after
    before=$(jq '[.hooks[]?[]?.hooks[]?] | length' "$snap" 2>/dev/null || echo 0)
    after=$(jq '[.hooks[]?[]?.hooks[]?] | length' "$tmp" 2>/dev/null || echo -1)
    if ! jq -e . "$tmp" >/dev/null 2>&1 || [ "$after" -lt "$before" ]; then
        rm -f "$tmp" "$snap"
        echo "install.sh: the settings.json merge did not look right, so your file was left alone" >&2
        echo "  it is unchanged, and a copy is at $SETTINGS_BAK" >&2
        return 1
    fi
    # Identical result means there is nothing to do, so neither file is touched.
    # That is what keeps an older backup intact: re-running the installer, which is
    # also the upgrade path, cannot overwrite the copy of your pre-kit config.
    if cmp -s "$tmp" "$SETTINGS"; then
        rm -f "$tmp" "$snap"
        echo "  hooks already wired; $SETTINGS left untouched"
        return 0
    fi
    if ! cmp -s "$snap" "$SETTINGS"; then
        rm -f "$tmp" "$snap"
        echo "install.sh: $SETTINGS changed while it was being read, so nothing was written" >&2
        echo "  another tool wrote it at the same moment. Re-run to merge against the new file." >&2
        return 1
    fi
    rm -f "$snap"
    # Nothing to back up when the file did not exist a moment ago; the rollback for
    # that case is removing it, which needs no copy.
    if [ "$SETTINGS_CREATED" -eq 0 ]; then cp "$SETTINGS" "$SETTINGS_BAK"; fi
    SETTINGS_TOUCHED=1
    mv "$tmp" "$SETTINGS"
    if [ "$SETTINGS_CREATED" -eq 1 ]
    then echo "  hooks wired into $SETTINGS (created; there was no settings.json before)"
    else echo "  hooks wired into $SETTINGS (previous contents: $SETTINGS_BAK)"; fi
}

hooks_unwire() {
    [ -f "$SETTINGS" ] || return 0
    [ -f "$SNIPPET" ] || { echo "install.sh: no settings.snippet.json — leaving hooks in place" >&2; return 0; }
    # Without jq the hooks cannot be removed safely, and the tree is about to go, so
    # say exactly what is left behind and how to finish by hand. The hooks stay
    # harmless meanwhile, since each exits quietly when its script is missing, but
    # silence would leave a config nobody knows is stale.
    command -v jq >/dev/null 2>&1 || {
        echo "install.sh: jq not found, so the hooks cannot be removed from $SETTINGS" >&2
        echo "  they will keep pointing at files this uninstall is about to delete." >&2
        echo "  Nothing breaks (each hook exits quietly when its script is gone). To tidy" >&2
        echo "  up, delete the lines naming these from $SETTINGS:" >&2
        echo "    version-check.sh  session-note.sh  session-guard.sh  session-drift.sh" >&2
        return 0; }
    if [ "$DRY" -eq 1 ]; then printf '  would: remove kit hooks from %s\n' "$SETTINGS"; return 0; fi
    # Staged NEXT TO settings.json, not in $TMPDIR: a rename within one directory is
    # atomic, while moving across filesystems is a copy that can be interrupted
    # partway and leave the config truncated.
    local tmp; tmp=$(mktemp "$SETTINGS.tmp.XXXXXX")
    local snap; snap=$(mktemp "$SETTINGS.snap.XXXXXX")
    cp "$SETTINGS" "$snap"
    # Prune upward so an emptied file keeps no scaffolding: our hooks, then groups
    # that became empty, then events, then the "hooks" key itself. Shapes we do not
    # recognise pass through untouched rather than being tidied away.
    jq -s "$JQ_LIB"'
      .[0] as $live | .[1] as $snip
      | ($snip | managed_names) as $managed
      | $live
      | if (.hooks | type) != "object" then .
        else .hooks = (.hooks
            | map_values(
                if type == "array" then
                    map(if (.hooks | type) == "array"
                        then .hooks |= map(select((refs($managed; true) | length) == 0))
                        else . end)
                    | map(select((.hooks | type) != "array" or (.hooks | length) > 0))
                else . end)
            | with_entries(select((.value | type) != "array" or (.value | length) > 0)))
          | if (.hooks | type) == "object" and (.hooks | length) == 0 then del(.hooks) else . end
        end
    ' "$snap" "$SNIPPET" >"$tmp"

    # Check before replacing. Removal is expected to shrink the file, so counting
    # totals proves nothing; what must hold is that every hook that was NOT ours
    # survived. Anything else means we were about to delete someone else's config.
    local keep_before keep_after
    keep_before=$(jq -s "$JQ_LIB"'
        .[0] as $live | .[1] as $snip | ($snip | managed_names) as $managed
        | [$live.hooks[]?[]?.hooks[]? | select((refs($managed; true) | length) == 0)] | length' \
        "$snap" "$SNIPPET" 2>/dev/null || echo -1)
    keep_after=$(jq '[.hooks[]?[]?.hooks[]?] | length' "$tmp" 2>/dev/null || echo -2)
    if ! jq -e . "$tmp" >/dev/null 2>&1 || [ "$keep_after" != "$keep_before" ]; then
        rm -f "$tmp" "$snap"
        echo "install.sh: removing the hooks would have changed something else, so your file was left alone" >&2
        echo "  it is unchanged, and a copy is at $SETTINGS_BAK" >&2
        return 1
    fi
    if cmp -s "$tmp" "$SETTINGS"; then
        rm -f "$tmp" "$snap"
        echo "  no kit hooks were wired; $SETTINGS left untouched"
        return 0
    fi
    if ! cmp -s "$snap" "$SETTINGS"; then
        rm -f "$tmp" "$snap"
        echo "install.sh: $SETTINGS changed while it was being read, so nothing was written" >&2
        echo "  the hooks are still wired. Re-run --uninstall to try again." >&2
        return 1
    fi
    rm -f "$snap"
    cp "$SETTINGS" "$SETTINGS_BAK"
    SETTINGS_TOUCHED=1
    mv "$tmp" "$SETTINGS"
    echo "  hooks removed from $SETTINGS (previous contents: $SETTINGS_BAK)"
}

if [ "$UNINSTALL" -eq 1 ]; then
    echo "uninstalling"
    # Unwire BEFORE the tree goes: the snippet that names our hooks may be the
    # installed copy. An uninstalled kit whose hooks still fire at a path that no
    # longer exists is the failure this half exists to prevent.
    hooks_unwire
    # Note DATA (~/.claude/session-notes) is deliberately left alone: it is user
    # content, not kit code, which is also why it lives outside $DEST_LIB.
    run rm -rf "$DEST_LIB"
    echo "removed $DEST_LIB"
    # Only a bare skill copy that passes the same ownership check install uses. A dir of
    # that name holding anything else is the user's, and survives with a word about it.
    for pair in "${SKILL_PAIRS[@]}"; do
        name="${pair%%|*}"; dest="${pair##*|}"
        [ -e "$dest" ] || continue
        if kit_owns_skill "$name" "$dest"; then
            run rm -rf "$dest"
            echo "removed the bare skill copy an older version left at $dest"
        else
            echo "skipped $dest — not written by this kit, so it was left alone"
        fi
    done
    echo "  the skills themselves come from the plugin. Remove it in this order:"
    echo "      claude plugin uninstall session-kit@session-kit"
    echo "      claude plugin marketplace remove session-kit"
    echo "  reversed, the uninstall cannot resolve the plugin and fails. Neither command"
    echo "  removes ~/.claude/plugins/cache/session-kit/ — delete that by hand if you want it gone."
    echo "(the knobs config went with it — it configures nothing once the kit is gone)"
    exit 0
fi

# --- preflight --------------------------------------------------------------

command -v jq >/dev/null 2>&1 || {
    echo "install.sh: jq is required (brew install jq)" >&2; exit 1; }

for f in core/sessions.sh naming/rename.sh notes/note.sh tests/smoke.sh config.example \
         settings.snippet.json \
         hooks/version-check.sh hooks/session-note.sh hooks/session-guard.sh hooks/session-drift.sh \
         handoff/export.sh handoff/import.sh handoff/split.sh handoff/claim.sh handoff/release.sh \
         skills/rename-session/SKILL.md skills/suggest-rename/SKILL.md skills/session-note/SKILL.md skills/handoff/SKILL.md; do
    [ -f "$ROOT/$f" ] || { echo "install.sh: missing $f — run from a full checkout" >&2; exit 1; }
done

# A settings.json that is already broken stops us before anything is written. The
# wiring step would fail on it at the very end anyway, after a full install, with
# nothing but a raw parser error to show for it. Failing here costs nothing and
# says which file to fix.
if [ -f "$SETTINGS" ] && ! jq -e 'type == "object"' "$SETTINGS" >/dev/null 2>&1; then
    echo "install.sh: $SETTINGS is not a valid JSON object, so the hooks cannot be wired" >&2
    echo "  fix or move that file and re-run. Nothing has been installed or changed." >&2
    exit 1
fi

# Parsing as an object is necessary and not sufficient. `hooks` has to be an object,
# and the events WE MERGE INTO have to be arrays, or the merge cannot run at all.
# Those shapes used to get all the way to hooks_wire's jq at the END of the run,
# after the tree and all three skills were already on disk: the install reported jq's
# own exit 5 and a raw type error, and the sentence written for this case never
# printed, because jq had exited first.
#
# Scoped to the snippet's own event keys, NOT to every event in the file. A foreign
# event of the wrong type is not our business: the merge never reads it, it survives
# an install and an uninstall untouched, and there is a test that says so. Refusing
# over it would mean judging config we did not write, which is the one thing this
# installer is built never to do. Deriving the list from the snippet keeps it the
# single source of truth, so wiring a new event cannot forget to widen this check.
#
# Nothing is repaired automatically either. A wrongly-typed `hooks` holds something
# this installer did not write, and guessing at it is the same overreach.
if [ -f "$SETTINGS" ] && ! jq -e --slurpfile snip "$SNIPPET" '
      ($snip[0].hooks | keys) as $ours
      | (.hooks // {}) as $h
      | ($h | type) == "object"
        and ([ $ours[]
               | $h[.]
               | select(. != null)
               | select((type != "array") or (any(.[]; type != "object")))
             ] | length) == 0
    ' "$SETTINGS" >/dev/null 2>&1; then
    echo "install.sh: $SETTINGS parses, but its \"hooks\" is not a shape we can merge into" >&2
    echo "  expected: \"hooks\" an object, and each event we wire an array of groups" >&2
    echo "  it will not rewrite what it did not write. Fix that key and re-run." >&2
    echo "  Nothing has been installed or changed." >&2
    exit 1
fi

# Refuse to install something the tests reject. CLAUDE_SESSION_KIT_NO_GATE exists for the
# suite itself, whose install fixtures call this installer — gating would recurse.
#
# The output is KEPT, not discarded. "tests fail, refusing to install" with nothing after
# it is unactionable in the two places it matters: a CI runner, where there is no terminal
# to re-run the suite from, and an intermittent failure, where a passing hand re-run
# destroys the evidence. Both happened. The log outlives a failed run on purpose; a passing
# run has nothing to explain, so it removes it.
if [ "$DRY" -eq 0 ] && [ -z "${CLAUDE_SESSION_KIT_NO_GATE:-}" ] && [ -f "$ROOT/tests/run.sh" ]; then
    gate_log=$(mktemp "${TMPDIR:-/tmp}/session-kit-gate.XXXXXX")
    if bash "$ROOT/tests/run.sh" >"$gate_log" 2>&1; then
        rm -f "$gate_log"
    else
        echo "install.sh: tests fail, refusing to install" >&2
        # The assertion and its expected/actual pair. A suite that died before asserting
        # prints no FAIL line at all, so fall back to the tail rather than saying nothing.
        grep -A2 '^  FAIL ' "$gate_log" >&2 || tail -n 20 "$gate_log" >&2
        echo "  full output: $gate_log" >&2
        echo "  re-run by hand: bash tests/run.sh" >&2
        exit 1
    fi
fi

# --- commit guardrail (checkout only) ----------------------------------------
#
# Wired via hooksPath so the TRACKED hook file stays the live one — updates arrive
# with git pull, nothing to re-copy. Blocks staged home paths / emails / denylisted
# terms; this repo once needed a history rewrite for exactly that leak. No-op when
# this is not a git checkout (an installed copy has no commits to guard).
if [ -d "$ROOT/.git" ] && [ -f "$ROOT/guardrail/pre-commit" ]; then
    run git -C "$ROOT" config core.hooksPath guardrail
    [ -f "$ROOT/guardrail/denylist.local" ] || run cp "$ROOT/guardrail/denylist.local.example" "$ROOT/guardrail/denylist.local"
fi

# --- libraries --------------------------------------------------------------

echo "installing to $DEST_LIB"
run mkdir -p "$DEST_LIB/core" "$DEST_LIB/naming" "$DEST_LIB/notes" "$DEST_LIB/tests" "$DEST_LIB/hooks" "$DEST_LIB/handoff"
run cp "$ROOT/core/sessions.sh"  "$DEST_LIB/core/sessions.sh"
run cp "$ROOT/naming/rename.sh"  "$DEST_LIB/naming/rename.sh"
run cp "$ROOT/notes/note.sh"     "$DEST_LIB/notes/note.sh"

# smoke.sh ships with the libraries because the version guard tells people to run it.
# Advice that names a file only a checkout has is advice most users cannot follow.
# It locates core/ as ../core relative to itself, so this layout works unchanged.
run cp "$ROOT/tests/smoke.sh"    "$DEST_LIB/tests/smoke.sh"

# Knobs: the example ships (and updates) every install; the LIVE config is seeded
# once and never overwritten, so user-edited values survive upgrades — same shape
# as the guardrail's denylist.local. Removed by --uninstall along with the kit.
run cp "$ROOT/config.example" "$DEST_LIB/config.example"
[ -f "$DEST_LIB/config" ] || run cp "$ROOT/config.example" "$DEST_LIB/config"

# The snippet ships with the kit so an installed copy can unwire itself, and so
# the manual paste path names a real file instead of a block in the README.
run cp "$ROOT/settings.snippet.json" "$DEST_LIB/settings.snippet.json"

# The SessionStart hook is installed but NOT wired up: adding it to settings.json
# is the user's call, not an installer's. Printed at the end instead.
run cp "$ROOT/hooks/version-check.sh" "$DEST_LIB/hooks/version-check.sh"
run cp "$ROOT/hooks/session-note.sh"  "$DEST_LIB/hooks/session-note.sh"
run cp "$ROOT/hooks/session-guard.sh" "$DEST_LIB/hooks/session-guard.sh"
run cp "$ROOT/hooks/session-drift.sh" "$DEST_LIB/hooks/session-drift.sh"
run chmod +x "$DEST_LIB/hooks/version-check.sh" "$DEST_LIB/hooks/session-note.sh" \
             "$DEST_LIB/hooks/session-guard.sh" "$DEST_LIB/hooks/session-drift.sh"

# The handoff commands install whole: export/import for cross-machine, then
# split/claim/release for same-machine. The skill's code blocks point here.
for h in export import split claim release; do
    run cp "$ROOT/handoff/$h.sh" "$DEST_LIB/handoff/$h.sh"
    run chmod +x "$DEST_LIB/handoff/$h.sh"
done

# --- skills -----------------------------------------------------------------
#
# Skills ship as a Claude Code plugin now, invoked /session-kit:<skill>, so this
# installer no longer writes ~/.claude/skills. A bare copy left there by an older
# version of this script registers under its un-namespaced name and shadows the
# plugin's, so each skill would exist twice.
#
# The checked-in SKILL.md names its libraries by absolute path rather than having them
# rewritten at copy time, which is what makes shipping them verbatim possible: a plugin
# is cloned with no shell step, so whatever the repo file says is what runs.
#
# The paths use $HOME rather than an expanded prefix, so one spelling serves both
# install paths. Consequence worth knowing: a CLAUDE_SESSION_KIT_PREFIX install gets
# skills pointing at ~/.claude/session-kit regardless of the prefix. That variable
# exists for the test harness, which never sources a skill.

for pair in "${SKILL_PAIRS[@]}"; do
    name="${pair%%|*}"; dest="${pair##*|}"

    # A relative source path ships a skill that silently cannot find its libraries.
    # Checked against the repo copy now rather than an installed one, because nothing is
    # installed here any more. The failure did not go away, it moved from "the rewrite
    # missed a line" to "someone added a relative line".
    if grep -qE '^\. (core|naming|notes)/|^handoff/' "$ROOT/skills/$name/SKILL.md"; then
        echo "install.sh: $name has a relative source path; it must be absolute" >&2
        exit 1
    fi

    [ -f "$dest/SKILL.md" ] || continue
    # Ours always carry our frontmatter name and a library path under session-kit/
    # (kit_owns_skill). A copy without both belongs to the user or another tool: report
    # it and leave it. Losing someone else's file is worse than the shadowing, so say
    # what the shadowing costs instead.
    if kit_owns_skill "$name" "$dest"; then
        run rm -rf "$dest"
        echo "retired the bare copy at $dest — the plugin supersedes it as /session-kit:$name"
    else
        echo "install.sh: $dest/SKILL.md was not written by this kit — left alone" >&2
        echo "  while it is there it shadows the plugin's /session-kit:$name" >&2
    fi
done

# --- verify -----------------------------------------------------------------

if [ "$DRY" -eq 0 ]; then
    # shellcheck source=/dev/null
    ( . "$DEST_LIB/naming/rename.sh" && rename_check_title x ) >/dev/null 2>&1 || {
        echo "install.sh: installed copy failed to load" >&2; exit 1; }
    ( . "$DEST_LIB/notes/note.sh" && type note_write ) >/dev/null 2>&1 || {
        echo "install.sh: installed notes module failed to load" >&2; exit 1; }
    echo "verified: installed copy loads"
fi

# --- record which release this is --------------------------------------------
#
# The deployed tree is a file copy with no .git, so `git describe` works in the
# checkout and returns nothing here. Without this the failure report names the
# Claude Code version, the shell and jq, and cannot name the kit, which is the one
# thing the reader of a bug report needs.
#
# Derived rather than maintained: a tracked VERSION file fails by lying the first
# time a tag ships without a bump, and a confident wrong version is worse than an
# absent one. Installing from a downloaded archive rather than a clone records
# "unknown", which is the honest answer for a tree whose provenance is unknowable.
if [ "$DRY" -eq 1 ]; then
    printf '  would: record the kit version in %s\n' "$DEST_LIB/.kit-version"
else
    kv=$(git -C "$ROOT" describe --tags --always --dirty 2>/dev/null) || kv=""
    printf '%s\n' "${kv:-unknown}" > "$DEST_LIB/.kit-version"
    echo "kit version: ${kv:-unknown}"
fi
# Record where the kit was installed from, so hook-side notices can name a real path
# instead of "your checkout". Only a git checkout is recorded: the deployed tree also
# carries install.sh (for re-verification and self-uninstall), and recording $DEST_LIB
# would make the advice circular, so a rerun from the deployed tree keeps the last
# checkout on record. The reader checks the recorded install.sh still exists before
# naming it, which covers a checkout that has since moved or been deleted.
if [ "$DRY" -eq 1 ]; then
    printf '  would: record the install source in %s\n' "$DEST_LIB/.kit-source"
elif git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    printf '%s\n' "$ROOT" > "$DEST_LIB/.kit-source"
fi

# --- hooks -------------------------------------------------------------------
#
# Deliberately the LAST thing the installer does. Everything above writes only
# inside the kit's own directories; this step is the one that edits a file the
# user shares with every other tool, so it happens only once the tree is fully
# installed and has been shown to load. A run that breaks earlier leaves
# settings.json exactly as it found it.

echo "wiring hooks"
hooks_wire

echo
# This installer is one half of a working install, so it has to say which half is missing
# and which command fixes it. Four states are distinguishable and they need different
# actions, so reporting a bare "installed / not installed" would send people to the wrong
# one. Read-only, so it runs under --dry-run too: previewing an install is exactly when
# knowing the plugin state is useful.
PLUG_MKT=session-kit; PLUG_NAME=session-kit
PLUG_CACHE="${CLAUDE_SESSION_KIT_PREFIX:-$HOME/.claude}/plugins/cache/$PLUG_MKT/$PLUG_NAME"
# What the plugin should be at, which is NOT this checkout's plugin.json. That file carries
# the open cycle's number the moment a release ships, so comparing against it told everyone
# on the newest release that they were behind and pointed them at a version that never
# shipped. Two honest answers instead, in order of authority: the tag the marketplace is
# pinned to, because that is the only version that user can receive, and otherwise the
# newest released changelog heading. The `|| true` guards matter under set -e: SETTINGS may
# not exist yet and either grep may match nothing, and both are ordinary states here.
PLUG_PIN=$(jq -r --arg m "$PLUG_MKT" '.extraKnownMarketplaces[$m].source.ref // empty' \
    "$SETTINGS" 2>/dev/null || true)
# `directory` is the development install: the marketplace points at a working tree and is read
# in place, with no clone and nothing to pin. Only a remote source has a ref to set.
PLUG_SRC=$(jq -r --arg m "$PLUG_MKT" '.extraKnownMarketplaces[$m].source.source // empty' \
    "$SETTINGS" 2>/dev/null || true)
case "$PLUG_PIN" in
  v[0-9]*.[0-9]*.[0-9]*|[0-9]*.[0-9]*.[0-9]*)
    PLUG_WANT="${PLUG_PIN#v}"; PLUG_WANT_SRC="the marketplace pin" ;;
  *)
    # A pin naming a branch lands here too: it carries no version, so the release is the
    # better answer than a branch name.
    PLUG_WANT=$(grep -E '^## ' "$ROOT/CHANGELOG.md" 2>/dev/null \
      | grep -viE 'unreleased' | head -1 | sed 's/^## *//;s/[^0-9.].*//' || true)
    PLUG_WANT_SRC="the newest release"
    [ -n "$PLUG_WANT" ] || {
      PLUG_WANT=$(jq -r .version "$ROOT/.claude-plugin/plugin.json" 2>/dev/null || true)
      PLUG_WANT_SRC="this checkout"; }  # no released heading yet: nothing better to offer
    ;;
esac
plugin_state() {
    [ -f "$SETTINGS" ] || { printf 'absent'; return; }
    if ! jq -e --arg k "$PLUG_NAME@$PLUG_MKT" '.enabledPlugins[$k] // false' "$SETTINGS" >/dev/null 2>&1; then
        if jq -e --arg m "$PLUG_MKT" '.extraKnownMarketplaces[$m] // false' "$SETTINGS" >/dev/null 2>&1
        then printf 'marketplace-only'; else printf 'absent'; fi
        return
    fi
    local have
    have=$(ls -d "$PLUG_CACHE"/*/ 2>/dev/null | while read -r d; do basename "$d"; done | sort -V | tail -1)
    if [ -z "$have" ]; then printf 'absent'
    elif [ "$have" = "$PLUG_WANT" ]; then printf 'current'
    elif [ "$(printf '%s\n%s\n' "$have" "$PLUG_WANT" | sort -V | tail -1)" = "$have" ]
    then printf 'ahead:%s' "$have"
    else printf 'stale:%s' "$have"; fi
}
# The checkout's own tag, and the release it builds on. Read here, before any command
# is printed, because every hint below names one. KIT_REL is the tag the printed
# commands pin to: the exact tag, else the nearest one behind HEAD, else the release a
# deployed tree recorded in .kit-version. Empty means no release is known, and the
# hints fall back to the unpinned form and say so.
KIT_TAG=""; KIT_IS_GIT=""; KIT_REL=""
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    KIT_IS_GIT=1
    KIT_TAG=$(git -C "$ROOT" describe --tags --exact-match HEAD 2>/dev/null || true)
    KIT_REL=$(git -C "$ROOT" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
elif [ -f "$ROOT/.kit-version" ]; then
    KIT_REL=$(sed -n '1s/^\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' "$ROOT/.kit-version")
fi
case "$KIT_REL" in v[0-9]*.[0-9]*.[0-9]*) ;; *) KIT_REL="" ;; esac
echo "done. hooks and libraries are in place."
PLUG_STATE=$(plugin_state)
case "$PLUG_STATE" in
  absent)
    echo "  the skills are NOT installed — they come from the plugin:"
    echo "      claude plugin marketplace add sabilmakbar/claude-session-kit${KIT_REL:+@$KIT_REL}"
    echo "      claude plugin install $PLUG_NAME@$PLUG_MKT"
    [ -n "$KIT_REL" ] || echo "  (unpinned: no release tag is known for this tree, so that follows the default branch)"
    echo "  without it the skills are missing; installed without this script they fail on"
    echo "  first use, because the libraries they source are not there." ;;
  marketplace-only)
    echo "  the marketplace is known but the plugin is not installed. One command left:"
    echo "      claude plugin install $PLUG_NAME@$PLUG_MKT" ;;
  current)
    echo "  the plugin is installed at $PLUG_WANT, matching $PLUG_WANT_SRC — nothing to do" ;;
  ahead:*)
    if [ "$PLUG_WANT_SRC" = "the marketplace pin" ]; then
      # A pin below an existing cache directory: the newest directory is the one that loads,
      # so the pin is not in effect and nothing else will ever say so. Nothing is deleted
      # here, because the cache belongs to Claude Code and a session may be holding it.
      echo "  the marketplace is pinned to $PLUG_PIN but the plugin cache holds ${PLUG_STATE#ahead:},"
      echo "  and the newest cached version is the one that loads. The pin has no effect while"
      echo "  that directory exists:"
      echo "      $PLUG_CACHE/${PLUG_STATE#ahead:}"
      echo "  removing it and running claude plugin install $PLUG_NAME@$PLUG_MKT is the remedy,"
      echo "  or pin forward to a release at or above ${PLUG_STATE#ahead:} instead."
    else
      echo "  the plugin is installed at ${PLUG_STATE#ahead:}, ahead of $PLUG_WANT:"
      echo "  the skills came from a source that is not a release: an unpinned marketplace"
      echo "  serves the default branch, and a local path serves your working tree. Either way"
      echo "  that number names a build nobody can install by version. Nothing is broken, and"
      echo "  on a development checkout this is the expected state."
    fi ;;
  stale:*)
    echo "  the plugin is installed at ${PLUG_STATE#stale:} but $PLUG_WANT_SRC is $PLUG_WANT:"
    echo "      claude plugin update $PLUG_NAME@$PLUG_MKT      (restart to apply)"
    echo "      /plugin update $PLUG_NAME@$PLUG_MKT          (same thing, only where the host offers it)"
    echo "  a version behind means the skills are the older copy, even though the hooks and"
    echo "  libraries this run just deployed are current." ;;
esac
# Skills this checkout ships that the installed plugin does not have. The version check
# above compares one number, so a plugin that predates a new skill can still read as
# "current" while the skill is missing and the other skills point at it. The list comes
# from skills/*/, so a new skill is covered without editing this block. Read-only, so it
# runs under --dry-run. Warns and carries on: the plugin is installed by a separate
# command, and a missing skill is not a reason to abort the hooks and libraries.
case "$PLUG_STATE" in
  current|ahead:*|stale:*)
    PLUG_DIR=$(ls -d "$PLUG_CACHE"/*/ 2>/dev/null | sort -V | tail -1 || true)
    PLUG_MISSING=""
    for d in "$ROOT"/skills/*/; do
        sk=$(basename "$d")
        [ -f "$PLUG_DIR/skills/$sk/SKILL.md" ] || PLUG_MISSING="$PLUG_MISSING $sk"
    done
    if [ -n "$PLUG_MISSING" ]; then
        echo "  warning: the installed plugin is missing skills this checkout ships:$PLUG_MISSING"
        echo "      claude plugin update $PLUG_NAME@$PLUG_MKT      (restart to apply)"
        echo "  skills that point at a missing one stop with a message instead of working."
    fi ;;
esac
# The pin and this checkout are two independent choices, and they can disagree with nothing
# reporting it later: a tree between tags carries a version git describe cannot reduce to
# digits, so the release accessor returns rc 1 and the daily halves notice stays quiet.
# Read-only like the block above, so a preview says it too. Reports rather than rewrites: the
# pin is the user's, and which half to move is theirs to pick.
case "$PLUG_PIN" in
  v[0-9]*.[0-9]*.[0-9]*|[0-9]*.[0-9]*.[0-9]*)
    if [ -z "$KIT_IS_GIT" ]; then :   # an archive tree has no version to compare the pin to
    elif [ -z "$KIT_TAG" ]; then
      echo "  the marketplace is pinned to $PLUG_PIN and this checkout is not on a tag."
      echo "  The skills stay at $PLUG_PIN while the hooks and libraries move past it, and"
      echo "  nothing reports the gap later: a development version has no number to compare."
      echo "  Re-add the marketplace at the tag you want, or drop the pin to follow main."
    elif [ "${KIT_TAG#v}" != "${PLUG_PIN#v}" ]; then
      echo "  the marketplace is pinned to $PLUG_PIN but this checkout is $KIT_TAG:"
      echo "      claude plugin marketplace add sabilmakbar/claude-session-kit@$KIT_TAG"
      echo "  puts both halves on one release. Without it they sit on different ones."
    fi ;;
  *)
    # No pin, or one naming a branch. Only worth a word when there is a tag to offer and a
    # remote marketplace to pin: an untagged checkout has no correct command to give, a
    # `directory` source is the development install and pinning it would end the edit loop,
    # and with no marketplace at all the block above already prints the two commands.
    if [ -n "$KIT_TAG" ] && [ "$PLUG_STATE" != absent ] \
       && { [ "$PLUG_SRC" = github ] || [ "$PLUG_SRC" = git ]; }; then
      echo "  the marketplace is not pinned, so the skills follow the default branch:"
      echo "      claude plugin marketplace add sabilmakbar/claude-session-kit@$KIT_TAG"
      echo "  which is the tag this checkout is on. Unpinned, the version recorded against the"
      echo "  skills names the next release rather than the one you installed."
    fi ;;
esac
# Whether this checkout is itself behind, from refs already fetched — no network call, so
# an offline install is unaffected. The plugin lives in its own clone under
# plugins/marketplaces, independent of this one, so a stale checkout and a stale plugin are
# two separate facts and each gets its own line.
kit_behind() {
    local up n
    up=$(git -C "$ROOT" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)
    [ -n "$up" ] || up=$(git -C "$ROOT" rev-parse --verify --quiet origin/main >/dev/null 2>&1 && echo origin/main)
    [ -n "$up" ] || return 1
    n=$(git -C "$ROOT" rev-list --count "HEAD..$up" 2>/dev/null) || return 1
    [ "${n:-0}" -gt 0 ] || return 1
    printf '%s %s' "$n" "$up"
}
# The command named is a tag, not a pull: a pull follows whatever the branch holds next,
# and a clone pinned to a tag has no branch to pull. Only a release newer than HEAD is
# worth naming; without one, a branch can still pull, and a detached (pinned) clone has
# nothing to move to, since only unreleased commits are ahead of it.
#
# "Newer" means a DESCENDANT of HEAD, proven by ancestry, never "not an ancestor of HEAD":
# that is also true of a tag whose history is simply missing, as in a shallow clone, and
# it named an older release as the upgrade.
kit_newer_tag() {
    local head t
    head=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null) || return 1
    for t in $(git -C "$ROOT" tag -l 'v[0-9]*' --sort=-v:refname 2>/dev/null); do
        [ "$(git -C "$ROOT" rev-parse "$t^{commit}" 2>/dev/null)" != "$head" ] || continue
        git -C "$ROOT" merge-base --is-ancestor HEAD "$t" 2>/dev/null || continue
        printf '%s' "$t"; return 0
    done
    return 1
}
if BEHIND=$(kit_behind); then
    echo "  this checkout is ${BEHIND%% *} commit(s) behind ${BEHIND##* } as of your last fetch:"
    if newest=$(kit_newer_tag); then
        echo "      git -C \"$ROOT\" fetch --tags && git -C \"$ROOT\" checkout $newest   then re-run this script"
        echo "  the plugin is a separate clone, so move its pin as well once the checkout is current:"
        echo "      claude plugin marketplace add sabilmakbar/claude-session-kit@$newest"
    elif git -C "$ROOT" symbolic-ref -q HEAD >/dev/null 2>&1; then
        echo "      git -C \"$ROOT\" pull   then re-run this script"
        echo "  no release is newer than this checkout, so that follows ${BEHIND##* } unpinned."
        echo "  the plugin is a separate clone, so update it as well once the checkout is current."
    else
        echo "  none of it is released yet, so a checkout off any branch has no newer tag to move to."
    fi
fi
echo "  they appear as /session-kit:suggest-rename, /session-kit:rename-session, /session-kit:session-note, /session-kit:handoff"
echo "timing knobs (drift cadence, pickup window) live in $DEST_LIB/config —"
echo "  uncomment a line to change one; upgrades never overwrite your edits."
echo "the libraries are usable directly too:"
echo "  . $DEST_LIB/core/sessions.sh && cs_list"
echo "if Claude Code updates and the kit warns that internals may have moved:"
echo "  bash $DEST_LIB/tests/smoke.sh"
echo
echo "four hooks are now wired in $SETTINGS:"
echo "  version-check   re-tests the kit after a Claude Code update"
echo "  session-note    hands a reopened session its own note back"
echo "  session-guard   points a split session at where the topic went"
echo "  session-drift   notices a stale title or a message in the wrong tab"
echo "they take effect in NEW sessions. To drop one, delete its line from"
echo "settings.json; ./install.sh --uninstall removes all four."
