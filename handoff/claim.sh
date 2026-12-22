#!/usr/bin/env bash
# handoff/claim.sh — complete a same-machine split from inside the FRESH session.
#
#   handoff/claim.sh <handoff-folder>
#
# The split recorded the link as pending because this session's id did not exist yet.
# Claiming completes it in both directions: the old session's marker gains the real
# destination (so its guard can name where the work went), and this session records
# where it came from. Then the note is printed — it is this session's seed context.
#
# The note's own '## Assertions' section is the quality check: after reading, the
# claiming agent must be able to restate each one FROM THE NOTE. That check is
# semantic, so it belongs to the agent (the handoff skill instructs it); this script
# checks structure only. Run it early — the old session is still alive, so an
# inadequate note can be fixed right now instead of discovered weeks later.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
. "$ROOT/core/sessions.sh"

[ $# -eq 1 ] || { echo "usage: claim.sh <handoff-folder>" >&2; exit 2; }
DIR="$1"
[ -d "$DIR" ] || { echo "claim: no such folder $DIR" >&2; exit 1; }
[ -r "$DIR/HANDOFF.md" ] || { echo "claim: $DIR has no HANDOFF.md" >&2; exit 1; }
[ -r "$DIR/from" ] || { echo "claim: $DIR has no 'from' file — not written by split.sh" >&2; exit 1; }
cs_have_deps || { echo "claim: jq not found" >&2; exit 1; }

NEW=$(cs_current_id)
[ -n "$NEW" ] || { echo "claim: no current session (CLAUDE_CODE_SESSION_ID unset)" >&2; exit 1; }

OLD=$(head -1 "$DIR/from" | tr -cd 'A-Za-z0-9-')
[ -n "$OLD" ] || { echo "claim: 'from' file is empty" >&2; exit 1; }
[ "$OLD" != "$NEW" ] || { echo "claim: this IS the session that split — claim from the fresh one" >&2; exit 1; }

HANDOFFS="$(_cs_home)/.claude/session-handoffs"
MARKER="$HANDOFFS/$OLD.handed"

# Complete the old side, if its marker still exists (it may have been released).
if [ -r "$MARKER" ]; then
    jq --arg to "$NEW" '.to = $to' "$MARKER" >"$MARKER.tmp" && mv "$MARKER.tmp" "$MARKER"
fi

mkdir -p "$HANDOFFS"
# One JSON line per claim, appended: a session can receive several handoffs, and
# overwriting kept only the latest source. release.sh removes just its own line.
jq -nc --arg from "$OLD" --arg dir "$DIR" --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{from:$from, folder:$dir, date:$date}' >>"$HANDOFFS/$NEW.claimed"

echo "claim: linked ${OLD:0:8} -> ${NEW:0:8}"
echo
echo "--- HANDOFF note (this session's seed context) ---"
cat "$DIR/HANDOFF.md"

# A fresh session is named from its first message, which says little about the work it was
# handed. This goes last, where the agent is reading, so it is told at the moment it can act.
# It asks for options only: suggest-rename applies nothing. The name and topic are data, so
# each is cut to one line and quoted, and the instruction around them is fixed text.
_one() { local s="${1//$'\n'/ }"; s="${s//$'\r'/ }"; printf '%s' "${s:0:200}"; }
NAME=$(cs_resolve_name "$NEW" 2>/dev/null || true)
TOPIC=""
if [ -r "$MARKER" ]; then TOPIC=$(jq -r '.topic // empty' "$MARKER" 2>/dev/null || true); fi
echo
echo "--- Title ---"
if [ -n "$TOPIC" ]; then
    printf 'This session is named "%s"; the handoff topic is "%s". Run the suggest-rename skill now, seeded with that topic, and show its options. Apply nothing until the user picks one.\n' \
        "$(_one "$NAME")" "$(_one "$TOPIC")"
else
    printf 'This session is named "%s". Run the suggest-rename skill now and show its options. Apply nothing until the user picks one.\n' \
        "$(_one "$NAME")"
fi
