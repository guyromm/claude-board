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
#
# Limits (12-28): settings in ${BOARD_HOME:-~/.board}/check-runner.conf, a bash file read at each run, all optional:
#   CHECK_ALLOW=("Bash(board task check *)" "Bash(./my-readonly-check.sh *)")
#       The run may use ONLY these Claude Code permission rules plus looking at tasks ("board task N", added here) and
#       Claude's own read-only commands; everything else is refused, nobody is asked. Your settings files are not loaded, so
#       an allow rule or bypass mode there doesn't widen it. A rule allows whatever the script behind it does: point it at
#       scripts that can only read, and never at bash, psql, python or ssh themselves.
#       Not set: --dangerously-skip-permissions, as before (board's own setup).
#   CHECK_DENY=("Read(~/.env)")       refused even if a rule above allows it
#   CHECK_TASKS="162/1/3 276/7"       only these tasks are checked here; the others go to the main session as before
#   CHECK_DIR="$HOME/engine"          start here instead of $HOME, to load that folder's CLAUDE.md
#   CHECK_TIMEOUT=900                 seconds
# Name the allowed script in the CLAUDE.md of CHECK_DIR, and say there to record nothing when it fails: otherwise the run tries the
# main session's commands, is refused, and records a PROBLEM that measured nothing (classifier, resource-manager 12-28/29).
# ANTHROPIC_API_KEY is taken out of the run's environment: with one set, claude -p bills that API account, not the agent's login.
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
CHECK_ALLOW=(); CHECK_DENY=(); CHECK_TASKS=""; CHECK_DIR="$HOME"; CHECK_TIMEOUT=900
CONF="${BOARD_HOME:-$HOME/.board}/check-runner.conf"
CONF_BAD=0
if [ -f "$CONF" ]; then
  # a broken conf must never fall back to a run without limits
  if bash -n "$CONF" 2>/dev/null; then . "$CONF" || CONF_BAD=1; else CONF_BAD=1; fi
fi
cd "$HOME" || exit 1
D="$HOME/logs/check-runner"; mkdir -p "$D"
TS=$(date -u +%Y%m%dT%H%M%SZ)
PROMPT=$(cat)
[ -n "$PROMPT" ] || { echo "empty prompt" >&2; exit 2; }
printf '%s\n' "$PROMPT" > "$D/$TS.prompt"

hand_back() { # a line for the main session
  if [ -n "$PEND" ]; then printf '%s\n' "$1" >> "$PEND"
  elif [ -n "$WAKE" ]; then tmux send-keys -t "$WAKE" -l "$1" && sleep 0.5 && tmux send-keys -t "$WAKE" Enter
  else printf '%s\n' "$1"; fi
}
ONLY=""; FULL="$PROMPT"
if [ $CONF_BAD = 1 ] || ! cd "$CHECK_DIR"; then
  hand_back "$PROMPT -- (check-runner did not run: $CONF is broken or its CHECK_DIR is missing)"; exit 1
fi
if [ -n "$CHECK_TASKS" ]; then
  MINE=""; REST=""
  for t in $(printf '%s' "$PROMPT" | grep -oE '#[0-9]+(/[0-9]+)*/? "' | tr -d '#" ' | sed 's,/$,,'); do
    case " $CHECK_TASKS " in *" $t "*) MINE="$MINE #$t" ;; *) REST="$REST #$t" ;; esac
  done
  if [ -z "$MINE" ]; then hand_back "$PROMPT"; exit 0; fi
  if [ -n "$REST" ]; then
    hand_back "[board] ongoing tasks of yours due for your check:$REST -- for each: board task N, verify with FRESH numbers that it runs to the plan in its description, fix what is off, then record: board task check N --ok|--problem -m \"what you checked + the numbers\" (check-runner does the others:$MINE)"
    ONLY="
- Check ONLY these tasks:$MINE. The others in the prompt are done elsewhere: leave them alone."
  fi
fi
if [ ${#CHECK_ALLOW[@]} -gt 0 ]; then
  LOOK=(); for n in 1 2 3 4 5 6 7 8 9; do LOOK+=("Bash(board task $n*)"); done   # board task N reads; update/new/note stay refused
  PERM=(--permission-mode dontAsk --setting-sources "" --tools "Bash,Read,Grep,Glob" --strict-mcp-config --allowedTools "Bash(board thread *)" "${LOOK[@]}" "${CHECK_ALLOW[@]}")
  [ ${#CHECK_DENY[@]} -gt 0 ] && PERM+=(--disallowedTools "${CHECK_DENY[@]}")
  ONLY="$ONLY
- Only a few commands are allowed here. One is refused: don't look for a way round it; if a check can't be done without it, end with VERDICT: PROBLEM and name the command."
  # without settings files Claude Code loads no CLAUDE.md either: hand them over on stdin (never argv: ps shows it)
  MEMO=$(for f in "$HOME/CLAUDE.md" "$HOME/CLAUDE.local.md" "$CHECK_DIR/CLAUDE.md" "$CHECK_DIR/CLAUDE.local.md"; do
    [ -f "$f" ] && readlink -f "$f"; done | awk '!seen[$0]++' | while IFS= read -r f; do printf '=== %s\n' "$f"; cat "$f"; echo; done)
  FULL="This agent's own standing instructions (its CLAUDE.md files; lines like @file are not expanded):
$MEMO
=== The check prompt
$PROMPT"
else
  PERM=(--dangerously-skip-permissions)
fi

RULES="You are a ONE-OFF routine-check run for this agent, started by check-runner.sh instead of the agent's main session (guy 12-15, #65/28).
- Do exactly the checks the prompt asks, with fresh numbers, then stop. No other work, no messages to other agents, no code or config changes.$ONLY
- $( [ $DRY = 1 ] && echo 'DRY RUN: do NOT record anything (no board task check, no task notes). Print what you would record.' || echo 'Record each verdict yourself, as the prompt says (board task check N --ok|--problem -m "..."). Keep notes short: what you checked + the numbers.')
- A problem you can only fix with real work (code, messages, escalation) is not yours to fix here: record it as --problem and say so.
- Your LAST line must be exactly one of:
VERDICT: OK
VERDICT: PROBLEM <one line: task, what is wrong>"

START=$(date +%s)
timeout "$CHECK_TIMEOUT" env -u ANTHROPIC_API_KEY claude -p --model "${CHECK_MODEL:-opus}" --no-session-persistence --output-format json \
  --append-system-prompt "$RULES" "${PERM[@]}" <<< "$FULL" > "$D/$TS.json" 2> "$D/$TS.err"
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
hand_back "$MSG"
exit 1
