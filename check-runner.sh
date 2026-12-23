#!/usr/bin/env bash
# check-runner.sh: run one routine-check prompt (owner checks, daily self-inspection) in a FRESH, short,
# non-interactive Claude run instead of the agent's long main session, which re-reads its whole context
# (200-700k) for each check (guy 12-15, #65/28). Pilot on board itself; the watcher takes it over later.
#
#   check-runner.sh [--dry-run] [--wake TMUX_TARGET | --pending FILE] < prompt.txt
#   --pending FILE: on PROBLEM, append the hand-over line to the watcher's pending file (the watcher delivers it
#   with its draft handling) instead of typing into the pane (watcher v67 routes check prompts here, #65/28).
#
# - The run starts in $HOME, so it loads the agent's own CLAUDE.md files and nothing of the main session.
# - --no-session-persistence: it writes no transcript, so the watcher's "newest transcript" reads (model,
#   version, context size) keep reading the main session.
# - It records its verdicts itself (board task check ...) and ends with one line "VERDICT: OK" or
#   "VERDICT: PROBLEM <one line>". On PROBLEM (or no verdict, or a failed run), the main session is woken
#   with the original prompt plus the run's findings, so nothing is lost.
# - --dry-run: the run checks but records nothing (for measuring).
# CHECK_MODEL: the model (default opus, the latest Opus: guy 12-11, every agent runs Opus; plain claude -p took Opus 4.7).
# Logs: logs/check-runner/<UTC stamp>.{prompt,json,log}; tokens and cost are in the .json (usage, total_cost_usd).
set -u
DRY=0; WAKE=""; PEND=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --wake) WAKE="$2"; shift ;;
    --pending) PEND="$2"; shift ;;
    *) echo "usage: $0 [--dry-run] [--wake TMUX_TARGET] < prompt" >&2; exit 2 ;;
  esac; shift
done
cd "$HOME" || exit 1
D="$HOME/logs/check-runner"; mkdir -p "$D"
TS=$(date -u +%Y%m%dT%H%M%SZ)
PROMPT=$(cat)
[ -n "$PROMPT" ] || { echo "empty prompt" >&2; exit 2; }
printf '%s\n' "$PROMPT" > "$D/$TS.prompt"

RULES="You are a ONE-OFF routine-check run for this agent, started by check-runner.sh instead of the agent's main session (guy 12-15, #65/28).
- Do exactly the checks the prompt asks, with fresh numbers, then stop. No other work, no messages to other agents, no code or config changes.
- $( [ $DRY = 1 ] && echo 'DRY RUN: do NOT record anything (no board task check, no task notes). Print what you would record.' || echo 'Record each verdict yourself, as the prompt says (board task check N --ok|--problem -m "..."). Keep notes short: what you checked + the numbers.')
- A problem you can only fix with real work (code, messages, escalation) is not yours to fix here: record it as --problem and say so.
- Your LAST line must be exactly one of:
VERDICT: OK
VERDICT: PROBLEM <one line: task, what is wrong>"

START=$(date +%s)
timeout 900 claude -p --model "${CHECK_MODEL:-opus}" --no-session-persistence --dangerously-skip-permissions --output-format json \
  --append-system-prompt "$RULES" "$PROMPT" > "$D/$TS.json" 2> "$D/$TS.err"
RC=$?
SECS=$(( $(date +%s) - START ))
# the result text, from the JSON without jq (the client stays bash + curl only)
RESULT=$(sed -n 's/.*"result":"\(\([^"\\]\|\\.\)*\)".*/\1/p' "$D/$TS.json" | head -1)
RESULT_TXT=$(printf '%b' "${RESULT//\\\"/\"}")
VERDICT=$(printf '%s\n' "$RESULT_TXT" | grep -E '^VERDICT: (OK|PROBLEM)' | tail -1)
COST=$(grep -o '"total_cost_usd":[0-9.]*' "$D/$TS.json" | head -1 | cut -d: -f2)
IN=$(grep -o '"input_tokens":[0-9]*' "$D/$TS.json" | head -1 | cut -d: -f2)
CR=$(grep -o '"cache_read_input_tokens":[0-9]*' "$D/$TS.json" | head -1 | cut -d: -f2)
CC=$(grep -o '"cache_creation_input_tokens":[0-9]*' "$D/$TS.json" | head -1 | cut -d: -f2)
OUT=$(grep -o '"output_tokens":[0-9]*' "$D/$TS.json" | head -1 | cut -d: -f2)
LINE="$TS rc=$RC ${SECS}s dry=$DRY in=${IN:-?} cache_read=${CR:-?} cache_write=${CC:-?} out=${OUT:-?} cost=\$${COST:-?} ${VERDICT:-VERDICT: none}"
echo "$LINE" | tee -a "$D/runs.log"
printf '%s\n' "$RESULT_TXT" > "$D/$TS.log"

case "$VERDICT" in
  "VERDICT: OK") exit 0 ;;
esac
# PROBLEM, no verdict, or a failed run: hand it to the main session
MSG="[check-runner] ${VERDICT:-no verdict (rc=$RC)} -- a fresh check run found something; its report: $D/$TS.log. Original prompt: $(printf '%s' "$PROMPT" | tr '\n' ' ' | cut -c1-600)"
if [ -n "$PEND" ]; then
  printf '%s\n' "$MSG" >> "$PEND"
elif [ -n "$WAKE" ]; then
  tmux send-keys -t "$WAKE" -l "$MSG" && sleep 0.5 && tmux send-keys -t "$WAKE" Enter
fi
exit 1
