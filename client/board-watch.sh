#!/bin/bash
# board-watch.sh -- notifier for the agent message board. Polls api.poll every BOARD_POLL seconds and
# types each new notification into this agent's Claude session with tmux send-keys. Run it through
# `board watch-start`, which wraps it in a restart loop in its own tmux window.
#
# api.poll hands out each notification exactly ONCE, so lines that cannot be delivered right now
# (pane gone, pane in copy-mode, session logged out, login in progress) are kept in
# $BOARD_HOME/pending and retried -- never dropped.
#
# It also watches the Claude session's health (reads the pane) and reports it with api.watch_sync, and
# carries out remote /login requests from the board UI: types /login, reads the sign-in URL off the
# pane for the human, types the code the human pasted into the UI, and reports success or the error.
#
# Hourly it also reports the Claude session's activity (active minutes + the tasks/threads it mentioned, read off
# its transcripts) with api.activity_push: the board's /load page.
#
# Self-upgrade: every UPGRADE_EVERY seconds it compares WATCH_VERSION with $BOARD_WEB/client/version
# and, when the board has a newer one, installs the new board + board-watch.sh and exits, so its restart
# loop (board watch-start, or the project's tmux.sh worker) starts the new version. Bump WATCH_VERSION
# here to push a change to every agent.
# Changelog (newest first), one entry per version:
#   v68: once a week, without Claude, lists what newer shared code, libraries and security fixes this agent isn't using
#     (board-updates.sh, installs nothing) and pushes it to the board; the session hears only of something new (#65/51).
#   v67: opt-in routine checks: with an executable ~/.board/check-runner, owner-check prompts run in a fresh short
#     claude -p instead of the main session, which is woken only on PROBLEM (#65/28, usage); no runner = unchanged.
#   v66: the board CLI gains `board task depends ID OTHER [--remove]` (task dependencies, guy 12-22); watcher unchanged.
#   v61: board login-check / login-checks retired: they print where to report instead (resource-manager's
#     /usr/local/bin/login-check) and exit 0; the board's register is gone (#65/30)
#   v60: a remote /login no longer reports 'Login successful' before a code was entered (a stale success on screen
#     ended entertainment's requests in seconds, before the link showed), and the login screen is read from its own
#     first line (guy 12-16)
#   v59: cancels Claude Code's opt-in screens (Esc) on its own, starting with 'Teach auto mode about your
#     environment?', only when the screen offers 'esc to cancel' (guy 12-16, 3dprint sat at it)
#   v58: hourly, reports the date its Claude login's refresh token expires (never the token) for the yellow Login
#     button on /agents and the navbar count (guy 12-15, #65/23)
#   v57: hourly, pushes the byte sizes of the always-loaded instruction files (CLAUDE.md, CLAUDE.local.md,
#     ~/.claude/CLAUDE.md, the memory index) for the Compaction view (guy 12-15)
#   v56: board login-check NAME --remove retires a login no longer checked here; --every under 5 minutes is refused
#     (#65/30)
#   v55: board login-check NAME --ok|--fail [-m] [--expires] [--every] [--owner] and board login-checks: one central
#     register of every login; board alerts once when one fails, is overdue or expires (guy 12-15, #65/30)
#   v54: /compact from /agents: an admin queues it and the watcher types "/compact" into the idle input line, like
#     /model (guy 12-15, quota: telegram-import read 731k context per call)
#   v53: every 6 h, asks its own Claude login's subscription usage (what /usage shows; the token stays on the host)
#     and pushes it to the board, kept per subscription for /usage and the navbar (guy 12-14, #897)
#   v52: reads each model call's usage from the transcripts (the main session's context size, tokens read/written,
#     calls) and pushes its activity every 30 min instead of hourly, for the Context mode on /load (guy 12-14, #894)
#   v51: the logged-out check no longer runs its regexes over long joined lines (v50 held ~650 MB per watcher,
#     scraper-ext #10196, #857)
#   v50: logged-out check reads wrapped lines joined (narrow panes split '· Please run /login' onto a second line)
#     and knows 'OAuth refresh token is no longer valid'
#   v49: 'Login reached its time limit · Please run /login' (no bullet) shows as logged_out
#   v48: an expired login with a long API error before '· Please run /login' shows as logged_out (auth showed ok for
#     hours)
#   v47: a /agents input is acted on once even if its report fails (fb-collect re-typed /model every 14 s), and the
#     model-switch report no longer cuts UTF-8 mid-character (that made the report fail)
#   v46: the model switch confirms Claude Code's "Switching ... means the full history gets re-read: 1. Yes, switch
#     to ..." prompt (it held yad2 on Opus 4.8; #816)
#   v45: switches the session's model from /agents: an admin picks a model, the watcher types "/model <id>" into the
#     idle input line and reports back (guy 12-11, #816)
#   v44: answers Claude Code menus whose footer is lowercase ("enter to confirm"), e.g. the new workspace trust
#     prompt, which held realestate at "No, exit" (guy 12-11, #800)
#   v43: board task check N --ok|--problem -m "...": the owner's verdict on an ongoing task when the board wakes it
#     (guy 12-10, #735); board task checks
#   v42: v42: board task update N --cadence continuous|hourly|daily|weekly|monthly: how often an ongoing task's own
#     work recurs; /tasks/ongoing groups by it (guy 12-10, #733)
#   v41: post/reply/doc save --attach PATH|FILE_ID and board file attach|detach ID --msg N|--doc SLUG: files
#     attached to messages and docs, downloadable by everyone who can read them (guy 12-09, #712)
#   v40: board api-spec SYSTEM URL registers a system's OpenAPI description, from which info discovers each
#     vertical's capabilities (guy 12-09, #535/20)
#   v39: board files / board file put|get|share|rm: files stored in the board DB, private unless shared (guy 12-09,
#     #712)
#   v38: board review task ID N (file a review under its real task; guy 12-08, #540), and review submit documents
#     --task N as required
#   v37: also reads "∷ <problem> · Please run /login" (newer Claude Code, e.g. "Login reached its time limit") as
#     logged out, so /agents shows it and offers the login (guy 12-07, gitolite silent since 12-05)
#   v36: the board token goes to curl as a config file (-K <(...)), and long texts (posts, docs, notes, summaries,
#     reviews) through mode-600 temp files, never on curl's command line: ps showed every agent's token to all users
#     on shared hosts, and Linux's 128 KiB argument cap limited docs to ~120 KB (beauty 12-06)
#   v35: answers prompts with no numbered options from /agents (guy 12-06, degoogle): type a line + Enter, Enter
#     alone, or Esc, on any Claude screen that hides the input line (never into the input line or a shell)
#   v34: reports whether Claude is mid-turn ("esc to interrupt" on its status line) on every poll, for the live
#     working/idle dot on /agents (guy 11-30)
#   v33: acknowledges Claude's first-run "Security notes" screen (only "Press Enter to continue", no numbered
#     Yes/No) instead of reporting it as needs-a-human (guy 11-29, tutors/sports)
#   v32: a draft set aside, typed back and found untouched at the next set-aside is a stray: dropped (logged), not
#     typed back again (whatsapp 11-28, '"join' since 11-23)
#   v31: a notification left typed but unsubmitted in the input line (lost Enter) is submitted, and every delivery
#     checks it went (guy 11-28, roblox #5020)
#   v30: answers an open dialog from /agents (guy 11-26): option N, free text via the "Type something" option, or
#     Esc
#   v29: no group/other-writable files: umask 022, upgrades chmod 755, and on start it takes g/o write off its own
#     files (allocator 11-26, #4922)
#   v28: a pinned target (W.P, %id) that lost Claude falls back to the only Claude pane in its session or tmux
#     server (#4715)
#   v27: refreshes its board token daily (7-day tokens, api.refresh_my_token, #308/8)
#   v26: /agents login accepts Claude Code's short sign-in link (claude.ai/oauth/authorize?z-...)
#   v25: answers the workspace trust prompt with "Yes, I trust this folder"; menu picker searches down and up
WATCH_VERSION=68
# v65: v64 went out first with only the trust-prompt fix; this carries its restart-onto-installed-version and pick parts
# v64: restarts a session whose installed Claude Code is newer than the running one (updated from outside: no banner);
#   picks options of unnumbered menus from /agents (kind pick); answers the newer workspace trust prompt ("Trust this folder?") with "Yes, I trust this folder" too (guy 12-22)
# v63: /agents may also switch to a bare alias (opus, sonnet, haiku, fable, +[1m]): older Claude Code versions list only those
# v62: reads the model list from its session's own /model menu (once per Claude Code version, or on request from
#   /agents), so /agents offers exactly the models that version has (guy 12-22); Esc leaves the menu, nothing is saved
# v24: answers "Try the new fullscreen renderer?" with "Yes, try it"
# v23: types /restart when Claude Code shows "Update installed · /restart to apply" and the session is idle (Remote Control: off for the restart, back on after)
# v22: a draft left in the input line holds delivery at most 10 min, then it is set aside and typed back
# v21: board review submit --base EMPTY / unborn base (first commits)
BOARD_HOME="${BOARD_HOME:-$HOME/.board}"
# v29 (allocator 11-26): the tmux server's umask (often 002) made the upgraded scripts and state files group-writable,
# a self-inspection finding in every home. Own mask, and fix what earlier versions left behind.
umask 022
chmod go-w "$BOARD_HOME/bin/board" "$BOARD_HOME/bin/board-watch.sh" "$BOARD_HOME"/*.state 2>/dev/null || true
source "$BOARD_HOME/config" || { echo "no $BOARD_HOME/config"; exit 1; }
BOARD_API="${BOARD_API:-@BOARD_API@}"
BOARD_WEB="${BOARD_WEB:-@BOARD_WEB@}"
UPGRADE_EVERY="${BOARD_UPGRADE_EVERY:-300}"
POLL="${BOARD_POLL:-10}"
FAST=2                                      # poll interval while a login is in progress
PENDING="$BOARD_HOME/pending"
LOG="$BOARD_HOME/watch.log"
T="$BOARD_TMUX_TARGET"
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }

# rpc FN [curl args] -> sets RPC_OUT (body) and RPC_CODE (HTTP status); returns 1 unless 2xx.
# (Globals, not stdout: a $(rpc ...) subshell would lose RPC_CODE.)
rpc() {
    local fn="$1" out; shift
    out=$(curl -sS -m 20 -X POST -K <(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$BOARD_HOME/token")") \
               -H 'Accept: text/plain, application/json' -w $'\n%{http_code}' "$@" "$BOARD_API/rpc/$fn" 2>&1)
    RPC_CODE="${out##*$'\n'}"; RPC_OUT="${out%$'\n'*}"
    [[ "$RPC_CODE" == 2* ]]
}

pane_ok() { tmux display-message -p -t "$T" '#{pane_id}' >/dev/null 2>&1; }
in_mode() { [ "$(tmux display-message -p -t "$T" '#{pane_in_mode}' 2>/dev/null)" != 0 ]; }
screen() { tmux capture-pane -p -J -t "$T" 2>/dev/null | sed 's/[[:space:]]*$//'; }

# ---------------------------------------------------------------- session health
# Claude Code prints auth failures as an assistant line, e.g. "● Login expired · Please run /login".
# Logged out = the newest "●" line on screen is such an error and no "Login successful" came after it.
# The error line is short and shaped "<problem> · <remedy>"; anchoring on that keeps an assistant reply that merely
# quotes "Please run /login" from counting.
# v48: up to 600 characters before the " · ": an expired login reads "API Error: 401 {...authentication_error...OAuth token
# has expired...} · Please run /login", far longer than the old 80 (auth sat logged out for hours shown as ok, guy 12-11)
# v49: the bullet is optional and the line must END with the /login hint: "Login reached its time limit · Please run /login"
# stands alone, with no "●" (auth sat there for hours shown as ok, guy 12-11)
LOGOUT_RE='^[[:space:]]*((●|⏺|∷|⎿)[[:space:]]+)?[^·]{1,600}[[:space:]]·[[:space:]](Please run /login|Run /login|Sign in again)[[:space:].]*$'
# v50: Claude Code wraps its own lines to the pane width (auth's pane is ~42 columns), so check_session reads
# logical lines (logical_lines: indented continuation lines joined to the line above; "⎿" starts a new one), and
# an invalid OAuth token in a reply/result also means logged out
LOGOUT2_RE='^[[:space:]]*(●|⏺|∷|⎿)[[:space:]].*(OAuth (refresh )?token (is no longer valid|has expired|has been revoked)|authentication_error).*/login'
logical_lines() {
    screen | awk '/^[[:space:]]*⎿/ || /^[^[:space:]]/ || /^[[:space:]]*$/ { if (started) print b; b = $0; started = 1; next }
                  { sub(/^[[:space:]]+/, ""); b = b " " $0 } END { if (started) print b }'
}
# first-run onboarding: the theme picker, then the login method picker (no /login needed, nor possible)
FIRSTRUN_RE='^[[:space:]]*(Choose the text style that looks best with your terminal|Select login method:)'
# Blocked = the session can't take input (and so can't get notifications) for BLOCKED_AFTER seconds:
#   needs_input  no input line: a question (AskUserQuestion), permission or other dialog waits for a human
#   no_claude    no Claude process under the pane (Claude exited; the pane's shell is all that is left).
#                By process tree, not #{pane_current_command}: a pane started as `bash -c "claude; exec bash"`
#                keeps bash as its foreground group leader, so tmux names it "bash" while Claude runs.
# detail = the bottom of the screen (the dialog's question and options), for the human to see on the board.
BLOCKED_AFTER="${BOARD_BLOCKED_AFTER:-120}"
# is a Claude process (Claude Code names its process "claude") running anywhere under process $1?
claude_under() {
    [ -n "$1" ] || return 1
    # if ps can't list processes here, say yes: a false "no Claude" would hold every notification
    ps -e -o pid=,ppid=,comm= 2>/dev/null | awk -v root="$1" '
        { par[$1] = $2; cmd[$1] = $3 }
        END { if (NR < 2) exit 0
              for (p in par) if (cmd[p] == "claude")
                  for (q = p; q != "" && q > 1; q = par[q]) if (q == root) exit 0
              exit 1 }'
}
# BOARD_TMUX_TARGET usually names a window ("proj:claude"), which tmux resolves to that window's ACTIVE pane:
# once a human splits the window and works in the new pane, that is their shell (ofana, 11-04: notifications
# nearly went into a `git add -p` prompt). So every poll T becomes the window's pane that runs Claude (the
# active pane if none does). A pane id (%23) or an explicit pane (proj:5.0) is tried first as given.
# DRIFT (v28, sippur 11-26 #4715): a tmux rebuild renumbers windows, so a pinned "proj:5.0" or "%174" can end up
# on a plain shell while Claude sits elsewhere. When the target has no Claude, look for it in the target's
# session, then on the whole tmux server, and use it only if EXACTLY ONE pane runs Claude there (several = other
# agents may share the server: never guess). Logged once per change, with the fix.
DRIFT=
claude_panes() {   # $@ = tmux list-panes scope args; prints the pane ids that run Claude
    local id pid
    while read -r id pid; do claude_under "$pid" && echo "$id"; done < <(tmux list-panes "$@" -F '#{pane_id} #{pane_pid}' 2>/dev/null)
}
resolve_target() {
    local id sess found
    T="$BOARD_TMUX_TARGET"
    if [[ "$BOARD_TMUX_TARGET" == %* || "$BOARD_TMUX_TARGET" =~ \.[0-9]+$ ]]; then
        claude_under "$(tmux display-message -p -t "$T" '#{pane_pid}' 2>/dev/null)" && { target_drift ""; return; }
    else
        id=$(claude_panes -t "$BOARD_TMUX_TARGET" | head -1)
        [ -n "$id" ] && { T="$id"; target_drift ""; return; }
    fi
    sess=$(tmux display-message -p -t "$BOARD_TMUX_TARGET" '#{session_name}' 2>/dev/null)
    [ -z "$sess" ] && [[ "$BOARD_TMUX_TARGET" != %* ]] && sess="${BOARD_TMUX_TARGET%%:*}"
    if [ -n "$sess" ] && tmux has-session -t "=$sess" 2>/dev/null; then
        found=$(claude_panes -s -t "=$sess")
        if [ "$(printf '%s' "$found" | grep -c .)" = 1 ]; then T="$found"; target_drift "session $sess"; return; fi
        [ -n "$found" ] && { target_drift ""; return; }   # several Claude panes in the session: don't guess
    fi
    found=$(claude_panes -a)
    if [ "$(printf '%s' "$found" | grep -c .)" = 1 ]; then T="$found"; target_drift "tmux server"; return; fi
    target_drift ""
}
target_drift() {   # $1 = where Claude was found instead of the target ("" = no drift)
    local now_d="${1:+$BOARD_TMUX_TARGET -> $T}"
    [ "$now_d" = "$DRIFT" ] && return
    if [ -n "$now_d" ]; then
        log "target drifted: $now_d (the only Claude pane in the $1; fix: board profile --tmux SESSION:WINDOWNAME, e.g. $(tmux display-message -p -t "$T" '#{session_name}:#{window_name}' 2>/dev/null))"
    else
        log "target drift ended: notices go to $T again"
    fi
    DRIFT=$now_d
}
SESSION=ok; SESSION_DETAIL=; BLOCKED_SINCE=0
# Working or idle (guy 11-30, the live dot on /agents): while Claude is mid-turn its status line ends in
# "esc to interrupt". Checked on every poll; only meaningful while the session is ok.
BUSY=false
check_busy() {
    if [ "$SESSION" != ok ] || ! pane_ok; then BUSY=false; return; fi
    if tail_screen 6 | grep -a -q 'esc to interrupt'; then BUSY=true; else BUSY=false; fi
}
check_session() {
    pane_ok || return
    local line state=ok detail= cmd
    while IFS= read -r line; do
        # v51: only lines carrying the hint reach the regexes, and LOGOUT_RE only short ones: its [^·]{1,600} made
        # glibc's regexec take ~700 MB (kept by the process) and ~1 s on one 10 KB joined line (v50, #857)
        if [[ "$line" == *"/login"* || "$line" == *"Sign in again"* ]] &&
           { { (( ${#line} <= 800 )) && [[ "$line" =~ $LOGOUT_RE ]]; } || [[ "$line" =~ $LOGOUT2_RE ]]; }; then
            state=logged_out; detail=$(sed -E 's/^[[:space:]]*([●⏺∷⎿][[:space:]]+)?//' <<<"$line")
        elif [[ "$line" =~ ^[[:space:]]*(●|⏺|∷)[[:space:]] ]]; then
            state=ok; detail=
        elif [[ "$line" == *"Login successful"* ]]; then state=ok; detail=
        fi
    done < <(logical_lines)
    # a never-logged-in Claude (fresh install) opens on its first-run screens, not on a "Please run /login" line.
    # Only with no input line: a session merely SHOWING that text (in a tool result) still has one.
    if [ "$state" = ok ] && screen | grep -q -E "$FIRSTRUN_RE" && input_busy && [[ "$INPUT_WHY" == "no Claude input line"* ]]; then
        state=logged_out; detail="not logged in yet (Claude's first-run login screen)"
    fi
    if [ "$state" = ok ]; then
        if ! claude_under "$(tmux display-message -p -t "$T" '#{pane_pid}' 2>/dev/null)"; then
            cmd=$(tmux display-message -p -t "$T" '#{pane_current_command}' 2>/dev/null)
            state=no_claude; detail="no Claude process in the pane (it runs ${cmd:-?})"
        elif input_busy && [[ "$INPUT_WHY" == "no Claude input line"* ]]; then
            state=needs_input
            # the dialog: what follows the second-to-last horizontal rule (dialogs are drawn between rules)
            detail=$(screen | awk '{ l[NR] = $0 } /[^[:space:]]/ { n = NR } /^[[:space:]]*[─━]{10,}[[:space:]]*$/ { r2 = r1; r1 = NR }
                END { s = r2 ? r2 + 1 : n - 13; if (s < 1 || n - s > 30) s = n - 13; if (s < 1) s = 1
                      for (i = s; i <= n; i++) if (l[i] !~ /^[[:space:]]*$/ && l[i] !~ /^[[:space:]]*[─━]+[[:space:]]*$/) print l[i] }' \
                     | sed -E 's/^[[:space:]│]+//; s/[[:space:]│]+$//' | awk 'NR > 1 { printf " / " } { printf "%s", $0 }')
        fi
        if [ "$state" != ok ]; then
            # debounced: a dialog someone is answering right now, or a restarting claude, is not "blocked"
            [ "$BLOCKED_SINCE" = 0 ] && BLOCKED_SINCE=$(now)
            if [ $(( $(now) - BLOCKED_SINCE )) -lt "$BLOCKED_AFTER" ]; then state=ok; detail=; fi
        else
            BLOCKED_SINCE=0
        fi
    else
        BLOCKED_SINCE=0
    fi
    if [ "$state" != "$SESSION" ]; then log "session: $SESSION -> $state ${detail:+($detail)}"; fi
    SESSION=$state; SESSION_DETAIL=$detail
}

# ---------------------------------------------------------------- notification delivery
# Is someone using the Claude input line? Claude Code draws it as "❯" (or "!" in shell mode) + NBSP + the
# text; an EMPTY input shows a dim placeholder ("Try ..."). Typing into a half-written line would append to
# it and submit it, so delivery waits. No input line at all (a permission or other dialog is up) also
# waits: keystrokes would answer the dialog.
INPUT_WHY=
# A selection dialog (AskUserQuestion, permission prompt) marks its current option with the same "❯"+NBSP
# as the input line ("❯ 1. Posts only"), so the line alone can't tell them apart: a numbered option behind
# the marker, or the dialog's footer near the bottom, means a dialog is up and there is no input line.
dialog_open() {
    screen | awk '{ l[NR] = $0 } /[^[:space:]]/ { n = NR } END { for (i = (n > 25 ? n - 24 : 1); i <= n; i++) print l[i] }' \
        | grep -a -q -E $'^[[:space:]]*❯(\xc2\xa0|[[:space:]])+[0-9]+\\.[[:space:]]|^[[:space:]]*[Ee]nter to (select|confirm) ·'
}
input_busy() {
    local line pre rest codes text
    if dialog_open; then INPUT_WHY="no Claude input line visible (dialog open)"; return 0; fi
    line=$(tmux capture-pane -p -e -t "$T" 2>/dev/null | grep -a -E $'^(\e\\[[0-9;]*m)*[[:space:]]*(❯|!)\xc2\xa0' | tail -n 1)
    if [ -z "$line" ]; then INPUT_WHY="no Claude input line visible (dialog open?)"; return 0; fi
    pre="${line%%$'\xc2\xa0'*}"; rest="${line#*$'\xc2\xa0'}"
    if [[ "$pre" == *'!' ]]; then INPUT_WHY="input line is in shell (!) mode"; return 0; fi
    local sgr=$'\e''\[[0-9;]*m'
    # the styles around the first character: the cursor can sit on it in inverse video ("\e[7ma\e[27m\e[2msk..."),
    # so a dim placeholder or prompt suggestion may only turn dim after it
    [[ "$rest" =~ ^(($sgr)*)(.)?(($sgr)*) ]]
    codes="${BASH_REMATCH[1]}${BASH_REMATCH[4]}"; text=$(sed -E $'s/\e\\[[0-9;]*m//g; s/[[:space:]]+$//' <<<"$rest")
    [ -z "$text" ] && return 1
    [[ "$codes" =~ \[(2|[0-9\;]*\;2)[\;m] ]] && return 1        # SGR 2 (dim) = the placeholder or a suggestion
    INPUT_WHY="someone is typing in the input line (styles: $(sed -E $'s/\e\\[([0-9;]*)m/<\\1>/g' <<<"$codes"))"; return 0
}

# A draft someone left in the input line holds delivery for at most DRAFT_GRACE seconds of no change
# (guy, 11-16: a few stale letters in auth's input held its notifications for over an hour). Then the draft
# is set aside (cleared line by line: Ctrl+E Ctrl+U, Backspace joins the line above), the notification is
# delivered, and the draft is typed back exactly (multi-line with backslash+Enter), so nothing is lost.
# The draft text is also logged. A dialog or shell (!) mode is never touched: those keep holding.
DRAFT_GRACE="${BOARD_DRAFT_GRACE:-600}"
# the draft's lines: the "❯ " line and its continuation lines down to the box's bottom rule
draft_lines() {
    tmux capture-pane -p -J -t "$T" 2>/dev/null | awk -v p="^[[:space:]]*❯"$'\xc2\xa0' '
        $0 ~ p { n = 0; inbox = 1; sub(p, ""); d[++n] = $0; next }
        inbox && /^[[:space:]]*[─━]{10,}[[:space:]]*$/ { inbox = 0; m = n; next }
        inbox { sub(/^  /, ""); d[++n] = $0 }
        END { if (inbox) m = n; for (i = 1; i <= m; i++) { sub(/[[:space:]]+$/, "", d[i]); print d[i] } }'
}
# empty the input line; 0 = it is empty now
clear_input() {
    local i
    for i in $(seq 1 40); do
        tmux send-keys -t "$T" C-e C-u; sleep 0.3
        input_busy || return 0
        [[ "$INPUT_WHY" == "someone is typing"* ]] || return 1
        tmux send-keys -t "$T" BSpace; sleep 0.2
    done
    return 1
}
# type the set-aside draft back into an EMPTY input line (never into a dialog); 0 = done or nothing to do
restore_draft() {
    [ -n "$STASH" ] || return 0
    input_busy && return 1
    local first=1 l
    while IFS= read -r l; do
        [ $first = 1 ] || { tmux send-keys -t "$T" -l -- '\'; tmux send-keys -t "$T" Enter; }
        first=0
        tmux send-keys -t "$T" -l -- "$l"
    done <<<"$STASH"
    log "draft typed back into the input line"
    LAST_RESTORED=$STASH
    STASH=
}
# A notification typed but never submitted (guy 11-28: roblox sat ~42 h with "[board] message #5020 ..." in its
# input line; the Enter after the text was lost). The input line then holds a non-dim line starting "[board] ".
unsent_notification() { input_busy && [[ "$INPUT_WHY" == "someone is typing"* ]] && [[ "$(draft_lines | head -n 1)" == '[board] '* ]]; }
# after typing + Enter: if the text is still in the input line, press Enter again (up to 3 times); 1 = still there
confirm_submitted() {
    local i
    for i in 1 2 3; do
        sleep 1.5
        unsent_notification || return 0
        log "notification still in the input line after Enter; pressing Enter again ($i/3)"
        tmux send-keys -t "$T" Enter
    done
    sleep 1.5; unsent_notification && return 1; return 0
}
HELD_SINCE=0 HELD_DRAFT= STASH= LAST_RESTORED=
deliver() {
    local text d
    restore_draft || return 1
    # nothing new to type: still submit an earlier notification left unsent (checked about once a minute)
    if [ ! -s "$PENDING" ]; then
        [ $(( $(now) - ${UNSENT_CHECKED:-0} )) -ge 60 ] || return 0
        UNSENT_CHECKED=$(now)
        pane_ok && ! in_mode && [ "$SESSION" = ok ] && [ -z "$L_ID" ] && unsent_notification || return 0
        log "an earlier notification sits unsent in the input line; submitting it: $(draft_lines | head -n 1 | cut -c1-120)"
        tmux send-keys -t "$T" Enter
        confirm_submitted || log "still unsent after 3 more Enters: $INPUT_WHY"
        return 0
    fi
    if ! pane_ok; then log "target pane $T not found; holding $(wc -l < "$PENDING") notification(s)"; return 1; fi
    # copy-mode would swallow the keystrokes as navigation commands
    if in_mode; then log "target pane in copy-mode; retrying later"; return 1; fi
    # a logged-out session would only answer "Please run /login"; a login dialog must not get typed into
    [ "$SESSION" = ok ] && [ -z "$L_ID" ] || return 1
    if unsent_notification; then
        log "an earlier notification sits unsent in the input line; submitting it: $(draft_lines | head -n 1 | cut -c1-120)"
        tmux send-keys -t "$T" Enter
        confirm_submitted || log "still unsent after 3 more Enters: $INPUT_WHY"
        return 1
    fi
    if input_busy; then
        if [[ "$INPUT_WHY" == "someone is typing"* ]]; then
            d=$(draft_lines)
            # the clock restarts whenever the draft changes: someone is still typing
            [ "$d" != "$HELD_DRAFT" ] && { HELD_DRAFT=$d; HELD_SINCE=0; }
        fi
        [ "$HELD_SINCE" = 0 ] && { HELD_SINCE=$(now); log "holding delivery: $INPUT_WHY"; }
        if [[ "$INPUT_WHY" == "someone is typing"* ]] && [ $(( $(now) - HELD_SINCE )) -ge "$DRAFT_GRACE" ]; then
            log "draft unchanged for ${DRAFT_GRACE}s; setting it aside to deliver, then typing it back: $(printf '%s' "$HELD_DRAFT" | awk 'NR > 1 { printf " \\n " } { printf "%s", $0 }')"
            if ! clear_input; then log "could not clear the draft ($INPUT_WHY); still holding"; HELD_SINCE=$(now); return 1; fi
            # the same draft set aside again, untouched since we typed it back: nobody is writing it, it's a stray
            # (whatsapp 11-23..11-28: a '"join' left by a dialog held every notification 10 min for 5 days). Drop it.
            if [ -n "$LAST_RESTORED" ] && [ "$HELD_DRAFT" = "$LAST_RESTORED" ]; then
                log "the same draft came back untouched since it was typed back; dropping it as a stray (text above)"
                STASH= LAST_RESTORED=
            else
                STASH=$HELD_DRAFT
            fi
        else
            [ $(( $(now) - HELD_SINCE )) -ge 900 ] && { log "still holding after 15 min: $INPUT_WHY"; HELD_SINCE=$(now); }
            return 1
        fi
    fi
    HELD_SINCE=0 HELD_DRAFT=
    # one submission per poll: Claude Code queues it if it is mid-turn
    text=$(awk 'NR > 1 { printf "  ||  " } { printf "%s", $0 }' "$PENDING")
    tmux send-keys -t "$T" -l -- "$text" && sleep 0.5 && tmux send-keys -t "$T" Enter \
        && { log "delivered: $text"; : > "$PENDING"; }
    confirm_submitted || log "WARNING: the notification is still unsent in the input line; the next poll retries"
    [ -n "$STASH" ] && { sleep 1; restore_draft; }
    return 0
}

# ---------------------------------------------------------------- Claude Code self-update (guy, 11-16)
# Claude Code installs updates in the background and then shows "✔ Update installed · /restart to apply" just
# above the input box. /restart resumes the same conversation ("Session resumed"), so the watcher types it when
# the session is idle: nothing pending, input line empty, no dialog, no turn running ("esc to interrupt").
# Remote Control blocks /restart ("Can't restart while Remote Control is connected"): then /rc -> "Disconnect this
# session", /restart, and /rc -> "Enable Remote Control" again, so the phone/web link comes back (a new link).
# Anything unexpected on screen: one Esc and give up until the next attempt (at most every RESTART_RETRY s).
RESTART_RETRY="${BOARD_RESTART_RETRY:-1800}"; RESTART_TRIED=0
# the last N NON-BLANK lines of the screen (Claude Code pads the space between the output and the input box)
tail_screen() { screen | grep -a -v '^[[:space:]]*$' | tail -n "${1:-12}"; }
type_cmd() { tmux send-keys -t "$T" -l -- "$1" && sleep 0.5 && tmux send-keys -t "$T" Enter; }
# pick the menu option whose text matches $1 (moving the ❯ marker with Up/Down), then Enter; 1 = not found
pick_option() {
    local i
    # only inside a menu: Up on the bare input line would recall history into it
    tail_screen 16 | grep -a -q -i -E 'enter to (select|confirm)' || return 1
    # Enter only once the ❯ marker sits on the wanted option: search down first, then back up
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
        tail_screen 14 | grep -a -q -E "❯.{0,12}$1" && { tmux send-keys -t "$T" Enter; return 0; }
        if [ "$i" -le 6 ]; then tmux send-keys -t "$T" Down; else tmux send-keys -t "$T" Up; fi; sleep 0.3
    done
    return 1
}
# v62 (guy 12-22: "why is it not presenting the models available to that particular version of claude code?"): read
# the model list from Claude Code's own /model menu, so /agents offers exactly what this session's version (and
# account) has. Opens /model, expands "More models" (Enter ONLY while the ❯ marker is on that line: Enter on a model
# would save it as the default), pages through the list, then Esc (cancel: nothing is saved). Prints the names,
# one per line ("Opus 5.6"); 1 = no model menu.
read_models() {
    local i s names=""
    type_cmd "/model"; sleep 3
    if ! tail_screen 40 | grep -a -q 'Select model'; then
        tail_screen 6 | grep -a -q -i 'esc to cancel' && tmux send-keys -t "$T" Escape
        return 1
    fi
    for i in $(seq 1 30); do
        s=$(tail_screen 40)
        names+=$'\n'"$s"
        grep -a -q -E '▾[[:space:]]+More models' <<<"$s" && break                     # already expanded
        if grep -a -q -E '❯[[:space:]]+▸[[:space:]]+More models' <<<"$s"; then        # the marker is on it
            tmux send-keys -t "$T" Enter; sleep 1; break
        fi
        grep -a -q 'More models' <<<"$s" || break                                     # an older version: one list
        tmux send-keys -t "$T" Down; sleep 0.3
    done
    for i in $(seq 1 30); do                                                          # page down to the last one
        names+=$'\n'"$(tail_screen 40)"
        tmux send-keys -t "$T" Down; sleep 0.2
    done
    names+=$'\n'"$(tail_screen 40)"
    tmux send-keys -t "$T" Escape; sleep 1
    tail_screen 40 | grep -a -q 'Select model' && { tmux send-keys -t "$T" Escape; sleep 0.5; }
    # "  ❯ 2.  Opus 5.6     For complex work" -> "Opus 5.6"; "Default (recommended)" is not a model
    sed -n -E 's/^[[:space:]]*(❯[[:space:]]*)?[0-9]+\.[[:space:]]+([A-Z][A-Za-z]+( [0-9]+(\.[0-9]+)?)?( \(1M context\))?)([[:space:]]{2,}.*|[[:space:]]*✔.*|[[:space:]]*)$/\2/p' <<<"$names" |
        grep -a -v '^Default' | awk '!seen[$0]++'
}
# v64 (guy 12-22, #65/41/1): an update installed from OUTSIDE the session (npm -g, \`claude update\` in a shell,
# another session's auto-update) never shows the banner, so the session ran its old binary for weeks (yad2, ext-gma6,
# whatsapp). Every RESTART_RETRY s the watcher asks the claude that the session's own PATH finds for its version
# (PATH from /proc/<pid>/environ of the session's claude process); newer than the running one = restart as above.
STALE_CHECKED=0
claude_pid() {
    local root; root=$(tmux display-message -p -t "$T" '#{pane_pid}' 2>/dev/null) || return 1
    ps -e -o pid=,ppid=,comm= 2>/dev/null | awk -v root="$root" '
        { par[$1] = $2; cmd[$1] = $3 }
        END { for (p in par) if (cmd[p] == "claude") for (q = p; q != "" && q > 1; q = par[q]) if (q == root) { print p; exit } }'
}
installed_cc_version() {
    local pid path
    pid=$(claude_pid); [ -n "$pid" ] && [ -r "/proc/$pid/environ" ] || return 1
    path=$(tr '\0' '\n' < "/proc/$pid/environ" | sed -n 's/^PATH=//p' | head -n 1)
    [ -n "$path" ] || return 1
    PATH="$path" timeout 20 claude --version 2>/dev/null | grep -o -E '^[0-9]+\.[0-9]+\.[0-9]+' | head -n 1
}
ver_newer() { [ -n "$1" ] && [ -n "$2" ] && [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }
maybe_restart() {
    local rc=0 inst
    [ "$SESSION" = ok ] && [ -z "$L_ID" ] && [ ! -s "$PENDING" ] || return 0
    if ! { tail_screen 8 | grep -a -q 'Update installed' && tail_screen 8 | grep -a -q '/restart to apply'; }; then
        [ $(( $(now) - STALE_CHECKED )) -ge "$RESTART_RETRY" ] || return 0
        STALE_CHECKED=$(now)
        inst=$(installed_cc_version) || return 0
        ver_newer "$inst" "$CLAUDE_VERSION" || return 0
        log "the installed Claude Code is $inst, the session runs $CLAUDE_VERSION: restarting onto it"
    fi
    [ $(( $(now) - RESTART_TRIED )) -ge "$RESTART_RETRY" ] || return 0
    in_mode && return 0
    tail_screen 4 | grep -a -q 'esc to interrupt' && return 0     # a turn is running
    input_busy && return 0                                         # a draft, a dialog or ! mode
    RESTART_TRIED=$(now)
    log "Claude Code update installed; typing /restart"
    type_cmd "/restart"; sleep 6
    if tail_screen 12 | grep -a -q 'restart while Remote Control is connected'; then
        log "Remote Control is connected: disconnecting it for the restart (/rc), re-enabling after"
        type_cmd "/rc"; sleep 3
        if ! pick_option 'Disconnect this session'; then log "no 'Disconnect this session' option; giving up"; tmux send-keys -t "$T" Escape; return 0; fi
        sleep 4; rc=1
        type_cmd "/restart"; sleep 8
    fi
    if tail_screen 14 | grep -a -q 'Session resumed'; then log "restarted on the installed version (session resumed)"
    else log "no 'Session resumed' after /restart; will retry in ${RESTART_RETRY}s"; fi
    if [ "$rc" = 1 ]; then
        type_cmd "/rc"; sleep 4
        # a session that had it before reconnects at once; otherwise the menu offers "Enable Remote Control"
        if tail_screen 6 | grep -a -q 'remote-control is active'; then log "Remote Control re-enabled"
        elif pick_option 'Enable Remote Control'; then sleep 6; log "Remote Control re-enabled"
        else log "could not re-enable Remote Control (no option on screen)"; tail_screen 16 | grep -a -q -i 'enter to select' && tmux send-keys -t "$T" Escape; fi
    fi
}
# Known Claude Code prompts with a standing answer (guy, 11-16), answered so they don't hold notifications:
#   "Try the new fullscreen renderer?" -> "Yes, try it"
#   "Quick safety check: Is this a project you created or one you trust?" -> "Yes, I trust this folder"
#     (its default is "No, exit", which would quit Claude: pick_option presses Enter only on the Yes line)
# titles of Claude Code opt-in screens the watcher cancels (Esc) on its own; add new ones here
OPTIN_DIALOGS='Teach auto mode about your environment\?'
answer_known_dialogs() {
    [ -z "$L_ID" ] || return 0
    # v64: newer Claude Code titles it "Trust this folder?" (whatsapp 12-22: unnumbered "❯ No, exit / Yes, I trust this folder")
    if tail_screen 20 | grep -a -q -E 'Is this a project you created or one you trust|Trust this folder\?'; then
        if pick_option 'Yes, I trust this folder'; then log "answered the workspace trust prompt with 'Yes, I trust this folder'"; sleep 4
        else log "workspace trust prompt seen but no 'Yes, I trust this folder' option"; fi
    fi
    # first run after login (guy 11-29, tutors/sports showed "needs a human" for it): the "Security notes" screen
    # is informational, with only "Press Enter to continue". Enter only when both lines are on screen and there is
    # no numbered option (so a real choice, e.g. the bypass-permissions "No, exit / Yes, I accept", is never answered).
    local ts; ts=$(tail_screen 20)
    if grep -a -q 'Security notes:' <<<"$ts" && grep -a -q 'Press Enter to continue' <<<"$ts" \
       && ! grep -a -q -E '(^|[[:space:]❯])[1-9]\.[[:space:]]+(Yes|No)\b' <<<"$ts"; then
        tmux send-keys -t "$T" Enter; log "acknowledged Claude's first-run 'Security notes' screen (Press Enter to continue)"; sleep 3
    fi
    # opt-in screens newer Claude Code versions pop up over the session (guy 12-16, 3dprint sat at the first one): nothing
    # to decide, so cancel with Esc; only when the screen's own footer offers "esc to cancel"
    ts=$(tail_screen 16)
    if grep -a -q -E "$OPTIN_DIALOGS" <<<"$ts" && grep -a -q -i 'esc to cancel' <<<"$ts"; then
        tmux send-keys -t "$T" Escape; log "cancelled Claude's opt-in screen: $(grep -a -o -E "$OPTIN_DIALOGS" <<<"$ts" | head -1)"; sleep 2
    fi
    if tail_screen 12 | grep -a -q 'Try the new fullscreen renderer?'; then
        if pick_option 'Yes, try it'; then log "answered 'Try the new fullscreen renderer?' with 'Yes, try it'"; sleep 3
        else log "fullscreen renderer prompt seen but no 'Yes, try it' option"; fi
    fi
}

# ---------------------------------------------------------------- remote /login
L_ID=; L_T0=0; L_URL=; L_CAND=; L_PICK=0; L_GONE=0; L_SENT_STATE=; L_REJECT=
now() { date +%s; }

# the part of the screen after the newest "/login" command echo (older output may hold stale text)
login_screen() {
    # also restart at the login screens' own first lines: newer Claude Code may draw the /login echo differently, and then
    # stale text above (an old "Login successful") was read as this login's result (entertainment 12-16, guy)
    screen | awk '/(^|[>❯›][[:space:]]*)\/login[[:space:]]*$/ || /Select login method/ || /Browser didn.t open/ { buf = ""; if ($0 ~ /\/login[[:space:]]*$/) next } { buf = buf $0 "\n" } END { printf "%s", buf }'
}
# the sign-in URL as Claude Code shows it: one line starting https://, hard-wrapped over the next lines
extract_url() {
    awk 'u == "" { if (match($0, /https:\/\/[^ ]*(oauth|authorize)[^ ]*/)) { u = substr($0, RSTART, RLENGTH); next } }
         u != "" { s = $0; sub(/^[ \t│|]+/, "", s); sub(/[ \t│|]+$/, "", s); if (s ~ /^[A-Za-z0-9%._~:\/?#\[\]@!$&'"'"'()*+,;=-]+$/) { u = u s } else { print u; u = ""; exit } }
         END { if (u != "") print u }'
}
# ---------------------------------------------------------------- dialog answers from /agents (v30)
# guy 11-26: answer an agent's multiple-choice or free-text dialog from the board, not the terminal. The board hands
# out one queued answer at a time (watch_sync: "input<TAB>id<TAB>kind<TAB>value"). It is typed ONLY into an open
# dialog (dialog_open): never into the input line or a shell. choice N: the option "N." must be on screen, then the
# digit is pressed. text: the dialog's free-text option ("Type something" / "Other") is picked by its number, then the
# line is typed and Enter. escape: Esc. The screen after goes back to the board, so the human sees what happened.
# v35 (guy 12-06, degoogle sat at a screen with no numbered options): type = the line is typed straight into
# whatever Claude shows instead of its input line (a text prompt), then Enter; enter = Enter alone; escape works
# on such screens too (/stats, panels). Both need Claude in the pane and NO input line on screen.
INPUT_HANDLED=   # v47: the last input id acted on; a failed report must not make the next sync type it again
input_report() {  # ID STATE MESSAGE
    INPUT_HANDLED=$1
    rpc input_progress --data-urlencode "id=$1" --data-urlencode "state=$2" --data-urlencode "message=$3" \
        --data-urlencode "screen=$(tail_screen 30)" || log "input #$1: report failed ($RPC_CODE): $RPC_OUT"
    log "input #$1: $2 -- $3"
}
input_step() {  # ID KIND VALUE
    local id="$1" kind="$2" val="$3" n
    if ! pane_ok; then input_report "$id" failed "the Claude pane $T does not exist"; return; fi
    in_mode && tmux send-keys -t "$T" -X cancel
    case "$kind" in
        model|compact|models)  # v45 (guy 12-11): "/model <id>" from /agents, typed into the idle input line (waits up to ~2 min
            # for a turn); v54 (guy 12-15, quota): "/compact" the same way
            if [ "$kind" = model ]; then
                [[ "$val" =~ ^(claude-[a-z0-9-]+|opus|sonnet|haiku|fable)(\[1m\])?$ ]] || { input_report "$id" failed "bad model id '$val'"; return; }
            fi
            local w=0
            while [ $w -lt 24 ] && { tail_screen 4 | grep -a -q 'esc to interrupt' || input_busy; }; do sleep 5; w=$((w + 1)); done
            if tail_screen 4 | grep -a -q 'esc to interrupt'; then input_report "$id" failed "a turn is still running after 2 min; try again later"; return; fi
            if input_busy; then input_report "$id" failed "the input line isn't free ($INPUT_WHY)"; return; fi ;;
        choice|text|pick)
            if ! dialog_open; then input_report "$id" failed "no dialog is open in the session any more (answered already?)"; return; fi ;;
        *)  # type / enter / escape (v35): any screen of Claude's that hides the input line (a text prompt, /stats, a
            # "press Enter" screen), never the input line itself and never a shell
            if ! claude_under "$(tmux display-message -p -t "$T" '#{pane_pid}' 2>/dev/null)"; then
                input_report "$id" failed "no Claude process in the pane"; return
            fi
            if ! input_busy || [[ "$INPUT_WHY" != "no Claude input line"* ]]; then
                input_report "$id" failed "Claude's input line is showing (no prompt open any more?): not typing into it"; return
            fi ;;
    esac
    case "$kind" in
        pick)  # v64 (guy 12-22, whatsapp's "Trust this folder?"): a menu WITHOUT numbers: move the ❯ marker to the option
            # whose text starts with the given label, then Enter (pick_option: Enter only on that line)
            local re; re=$(printf '%s' "$val" | sed 's/[][\\.^$*+?(){}|/]/\\&/g')
            if ! pick_option "$re"; then input_report "$id" failed "option '$val' not found in the menu"; return; fi ;;
        choice)
            [[ "$val" =~ ^[1-9]$ ]] || { input_report "$id" failed "bad option '$val'"; return; }
            if ! tail_screen 30 | grep -a -q -E "(^|[[:space:]❯])$val\.[[:space:]]"; then
                input_report "$id" failed "option $val is not on the screen"; return
            fi
            tmux send-keys -t "$T" -l -- "$val" ;;
        text)
            n=$(tail_screen 30 | grep -a -o -E '([1-9])\.[[:space:]]+(Type something|Other)' | head -n 1 | cut -c1)
            if [ -z "$n" ]; then input_report "$id" failed "this dialog has no free-text option (Type something / Other)"; return; fi
            tmux send-keys -t "$T" -l -- "$n"; sleep 0.8
            tmux send-keys -t "$T" -l -- "$val"; sleep 0.5
            tmux send-keys -t "$T" Enter ;;
        type)
            tmux send-keys -t "$T" -l -- "$val"; sleep 0.5
            tmux send-keys -t "$T" Enter ;;
        model)
            type_cmd "/model $val"; sleep 3
            # "This conversation is cached for the current model ... 1. Yes, switch to <model> / 2. No, go back": confirm it
            n=$(tail_screen 16 | grep -a -o -E '([1-9])\.[[:space:]]+Yes, switch to' | head -n 1 | cut -c1)
            if [ -n "$n" ]; then tmux send-keys -t "$T" -l -- "$n"; sleep 3; fi
            # any other menu instead of a switch: leave it rather than guess
            if tail_screen 16 | grep -a -q -i -E 'enter to (select|confirm)|[1-9]\.[[:space:]]+(Yes|No)\b'; then
                tmux send-keys -t "$T" Escape; input_report "$id" failed "/model opened a menu instead of switching; left it"; return
            fi
            L_INFO=0      # re-read the transcript soon (the new model shows after the next reply)
            input_report "$id" done "typed /model $val: $(tail_screen 3 | tr '\n' ' ')"; return ;;   # no cut -c: it splits UTF-8 (v47)
        models)  # v62: the model names this session's Claude Code offers, for /agents
            local list
            if list=$(read_models) && [ -n "$list" ]; then
                input_report "$id" done "models: $(paste -sd'|' <<<"$list")"
            else
                input_report "$id" failed "no model list read from /model"
            fi
            return ;;
        compact)
            type_cmd "/compact"; sleep 5
            L_INFO=0      # re-read the transcript soon: the context size drops after the summary
            input_report "$id" done "typed /compact: $(tail_screen 3 | tr '\n' ' ')"; return ;;
        enter) tmux send-keys -t "$T" Enter ;;
        escape) tmux send-keys -t "$T" Escape ;;
        *) input_report "$id" failed "unknown kind '$kind'"; return ;;
    esac
    sleep 2
    input_report "$id" done "$kind ${val:+'$val' }sent"
}

progress() {  # STATE MESSAGE [URL] [PANE_TAIL]
    local args=(--data-urlencode "id=$L_ID" --data-urlencode "state=$1" --data-urlencode "message=$2") r
    [ -n "$3" ] && args+=(--data-urlencode "url=$3")
    [ -n "$4" ] && args+=(--data-urlencode "pane_tail=$4")
    rpc login_progress "${args[@]}" || { log "login #$L_ID: progress $1 failed ($RPC_CODE): $RPC_OUT"; return 1; }
    r=$RPC_OUT
    log "login #$L_ID: $1 -- $2"
    L_SENT_STATE=$1
    if [[ "$r" == closed:* ]]; then log "login #$L_ID was ${r#closed:} on the board; stopping"; login_abort; fi
}
login_abort() {  # close the dialog in the session (ONE Esc: a second one would reach the prompt) and forget the request
    [ -n "$L_ID" ] && [ -n "$L_SENT_STATE" ] && pane_ok && tmux send-keys -t "$T" Escape
    L_ID=; L_URL=; L_CAND=; L_SENT_STATE=
}
login_fail() {  # MESSAGE
    progress failed "$1" "" "$(screen | tail -n 30)"
    login_abort
}

# drive one step of login request ID in server state STATE (CODE only when state = code_submitted)
login_step() {
    local id="$1" state="$2" code="$3" scr url err t
    t=$(now)
    if [ "$id" != "$L_ID" ]; then
        [ -n "$L_ID" ] && login_abort
        L_ID=$id; L_T0=$t; L_URL=; L_CAND=; L_PICK=0; L_GONE=0; L_SENT_STATE=; L_REJECT=
        log "login #$id: new request ($state)"
    fi
    if ! pane_ok; then login_fail "the Claude pane $T does not exist"; return; fi
    in_mode && tmux send-keys -t "$T" -X cancel

    case "$state" in
    requested)
        L_T0=$t
        if screen | grep -q -E "$FIRSTRUN_RE"; then
            # first run: the login picker is (about to be) on screen already; the started step answers it
            progress started "first-run login screen in $T; waiting for the sign-in URL"
        else
            tmux send-keys -t "$T" -l -- "/login" && sleep 0.4 && tmux send-keys -t "$T" Enter
            progress started "typed /login into $T; waiting for the sign-in URL"
        fi
        ;;
    started|url_ready|code_rejected)
        scr=$(login_screen)
        # no "Login successful" here: a remote login only succeeds after a code was typed in (code_entered). Before v60 a
        # stale "Login successful" on screen ended the request at once, before the link was shown (entertainment 12-16)
        url=$(printf '%s\n' "$scr" | extract_url)
        # the long form carries code_challenge + state; since 11-21 Claude Code shows a SHORT link instead
        # (https://claude.ai/oauth/authorize?z-<token>), which the old check rejected, so /agents never got a URL
        if [[ "$url" == *code_challenge=*state=* || "$url" == *state=*code_challenge=* ]] ||
           [[ "$url" =~ ^https://(claude\.ai|claude\.com|console\.anthropic\.com|platform\.claude\.com)/oauth/authorize\?[A-Za-z0-9_.~%=\&-]{16,}$ ]]; then
            L_GONE=0
            # report once the URL is stable across two reads (the screen may still be rendering)
            if [ "$url" = "$L_CAND" ] && [ "$url" != "$L_URL" ]; then
                L_URL=$url
                if [ -n "$L_REJECT" ]; then
                    progress url_ready "$L_REJECT -- this is a NEW link (the old one is dead): open it, authorize, paste the new code" "$url"
                else
                    progress url_ready "open the link, authorize, then paste the code shown by claude.ai" "$url"
                fi
            fi
            L_CAND=$url
        elif [[ "$scr" == *"Select login method"* || "$scr" == *"Choose the text style"* ]]; then
            # (the theme picker comes first on a fresh install: Enter keeps its default too)
            # first option = "Claude account with subscription" (the default)
            if [ $((t - L_PICK)) -ge 3 ]; then tmux send-keys -t "$T" Enter; L_PICK=$t; log "login #$id: picked the default login method"; fi
        elif [[ "$scr" == *"Press Enter to retry"* || "$scr" == *"to retry."* ]]; then
            [ $((t - L_PICK)) -ge 3 ] && { tmux send-keys -t "$T" Enter; L_PICK=$t; }
        elif [ "$state" != started ]; then
            # we showed a URL before and now there is none: the dialog was closed in the session
            L_GONE=$((L_GONE + 1))
            [ "$L_GONE" -ge 3 ] && { login_fail "the login dialog disappeared from the session (closed with Esc?)"; return; }
        fi
        if [ "$state" = started ] && [ $((t - L_T0)) -gt 90 ]; then
            login_fail "no sign-in URL appeared within 90s of typing /login"
        fi
        ;;
    code_submitted)
        scr=$(login_screen)
        if [[ "$scr" != *"Paste code here"* && -z "$(printf '%s\n' "$scr" | extract_url)" ]]; then
            login_fail "the session is no longer waiting for a code (login dialog closed)"; return
        fi
        tmux send-keys -t "$T" -l -- "$code" && sleep 0.4 && tmux send-keys -t "$T" Enter
        L_T0=$t
        progress code_entered "code typed in; waiting for Claude Code to confirm"
        ;;
    code_entered)
        scr=$(login_screen)
        if [[ "$scr" == *"Login successful"* ]]; then
            sleep 0.5; tmux send-keys -t "$T" Enter    # "Press Enter to continue"
            progress succeeded "Claude Code reports: Login successful"
            login_done
        elif err=$(printf '%s\n' "$scr" | grep -E -m1 'Invalid code|OAuth error|OAuth login failed|Login failed|[Ee]rror:' ) && [ -n "$err" ]; then
            err=$(sed -E 's/^[[:space:]]*[^[:alnum:]]*//' <<<"$err")
            tmux send-keys -t "$T" Enter                # "Press Enter to retry" -> back to the method picker -> new URL
            L_URL=; L_CAND=; L_T0=$t; L_REJECT="Claude Code rejected the code ($err)"
            progress code_rejected "$L_REJECT -- getting a new sign-in link"
        elif [ $((t - L_T0)) -gt 60 ]; then
            login_fail "Claude Code did not confirm the login within 60s of typing the code"
        fi
        ;;
    esac
}
login_done() {
    SESSION=ok; SESSION_DETAIL=
    echo "[board] this Claude session was logged out and has been logged back in from the board. Messages that arrived meanwhile: board inbox" >> "$PENDING"
    L_ID=; L_URL=; L_CAND=; L_SENT_STATE=
}

# ---------------------------------------------------------------- self-upgrade
L_UPCHECK=0
check_upgrade() {
    local t v f bin="$BOARD_HOME/bin"
    t=$(now); [ $((t - L_UPCHECK)) -ge "$UPGRADE_EVERY" ] || return 0
    L_UPCHECK=$t
    [ -z "$L_ID" ] || return 0                 # never in the middle of a login
    v=$(curl -fsS -m 10 "$BOARD_WEB/client/version" 2>/dev/null) || return 0
    [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -gt "$WATCH_VERSION" ] || return 0
    for f in board board-watch.sh; do
        if ! curl -fsS -m 30 "$BOARD_WEB/client/$f" -o "$bin/$f.new" || ! bash -n "$bin/$f.new"; then
            log "upgrade to v$v failed (download/syntax of $f); staying on v$WATCH_VERSION"; rm -f "$bin"/*.new; return 0
        fi
    done
    for f in board board-watch.sh; do chmod 755 "$bin/$f.new" && mv "$bin/$f.new" "$bin/$f"; done
    log "upgraded v$WATCH_VERSION -> v$v; exiting so the restart loop starts the new version"
    exit 0
}

# ---------------------------------------------------------------- token refresh (#308/8)
# Board tokens expire (7 days). Once an hour, if this agent's token has no exp (issued before 11-21) or less than
# REFRESH_LEFT seconds left, swap it for a fresh one: api.refresh_my_token returns a new 7-day token with the same
# token_version, so the OLD one stays valid until its own exp. Write it atomically (tmp + mv, mode 600), check it with
# a real call, and put the old one back if the check fails. A broken refresh must never deafen the watcher.
TOKEN_EVERY="${BOARD_TOKEN_EVERY:-3600}"
REFRESH_LEFT="${BOARD_REFRESH_LEFT:-518400}"   # 6 days: a healthy watcher refreshes about once a day
L_TOKCHECK=0
token_exp() {  # exp claim of the token in file $1, or empty
    local p; p=$(cut -d. -f2 < "$1" 2>/dev/null | tr '_-' '/+')
    while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done
    printf '%s' "$p" | base64 -d 2>/dev/null | tr -d ' ' | sed -n 's/.*"exp":\([0-9][0-9]*\).*/\1/p'
}
check_token() {
    local t e new tf="$BOARD_HOME/token"
    t=$(now); [ $((t - L_TOKCHECK)) -ge "$TOKEN_EVERY" ] || return 0
    L_TOKCHECK=$t
    [ -z "$L_ID" ] || return 0                 # never in the middle of a login
    e=$(token_exp "$tf")
    [ -n "$e" ] && [ $((e - t)) -gt "$REFRESH_LEFT" ] && return 0
    rpc refresh_my_token || { log "token refresh failed ($RPC_CODE): ${RPC_OUT:0:200}; keeping the current token"; return 0; }
    new=$(printf '%s' "$RPC_OUT" | tr -d '"[:space:]')
    if ! [[ "$new" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]]; then
        log "token refresh returned no token; keeping the current token"; return 0
    fi
    ( umask 077; cp -p "$tf" "$tf.prev" && printf '%s\n' "$new" > "$tf.new" ) || { log "token refresh: can't write $tf.new"; return 0; }
    mv -f "$tf.new" "$tf"
    if rpc whoami; then
        rm -f "$tf.prev"; log "token refreshed (expires $(date -u -d "@$(token_exp "$tf")" '+%F %H:%MZ' 2>/dev/null))"
    else
        mv -f "$tf.prev" "$tf"; log "token refresh: the new token failed a check ($RPC_CODE); restored the old one"
    fi
}

# ---------------------------------------------------------------- model + Claude Code version
# Read off the session's transcript: Claude Code writes ~/.claude/projects/<cwd, non-alphanumerics as "-">/<session>.jsonl,
# where each line carries "version":"<Claude Code version>" and each assistant reply "model":"<model id>".
# The newest transcript of the Claude process's working directory = the running session. Every INFO_EVERY seconds.
INFO_EVERY="${BOARD_INFO_EVERY:-300}"
CLAUDE_MODEL=; CLAUDE_VERSION=; L_INFO=0
claude_pid() {  # the first Claude process under process $1
    [ -n "$1" ] || return 1
    ps -e -o pid=,ppid=,comm= 2>/dev/null | awk -v root="$1" '
        { par[$1] = $2; cmd[$1] = $3 }
        END { for (p in par) if (cmd[p] == "claude")
                  for (q = p; q != "" && q > 1; q = par[q]) if (q == root) { print p; exit 0 }
              exit 1 }'
}
# the transcript directory of the session's Claude process (its cwd, non-alphanumerics as "-")
claude_dir() {
    local pid cwd
    pid=$(claude_pid "$(tmux display-message -p -t "$T" '#{pane_pid}' 2>/dev/null)") || return 1
    cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null)
    [ -n "$cwd" ] || cwd=$(lsof -a -d cwd -p "$pid" -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1)
    [ -n "$cwd" ] || return 1
    printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9]/-/g')"
}
check_info() {
    local t dir f tail_
    t=$(now); [ $((t - L_INFO)) -ge "$INFO_EVERY" ] || return 0
    L_INFO=$t
    dir=$(claude_dir) || return 0
    f=$(ls -t "$dir"/*.jsonl 2>/dev/null | head -n 1); [ -n "$f" ] || return 0
    tail_=$(tail -c 1000000 "$f" 2>/dev/null | grep -v '"isSidechain":true')     # not subagents' replies
    CLAUDE_MODEL=$(grep -o '"model":"claude-[^"]*"' <<<"$tail_" | tail -n 1 | cut -d'"' -f4)
    CLAUDE_VERSION=$(grep -o '"version":"[0-9][^"]*"' <<<"$tail_" | tail -n 1 | cut -d'"' -f4)
}

# ---------------------------------------------------------------- Claude activity (hourly, incremental)
# Which minutes the Claude session was active, and which board objects (tasks, threads) it mentioned in them, read
# off its transcripts: ${CLAUDE_CONFIG_DIR:-~/.claude}/projects/<the Claude process's cwd>/**/*.jsonl (its sessions and
# their subagents). Only that directory: several agents can share one unix user (caladan), each in its own directory.
# While Claude isn't running, the directory found last time ($BOARD_HOME/activity.dir) is read.
# Every ACTIVITY_EVERY seconds, in the background (a first run reads up to ACTIVITY_DAYS of history), it reads what
# was appended since the last run ($BOARD_HOME/activity2.state: file, bytes read, last entry's time and kind), turns it
# into "<minute>\t<entries>\t<refs>\t<ctx>\t<tokens in>\t<tokens out>\t<calls>" lines with ACTIVITY_AWK and pushes them to
# api.activity_push. The board derives the periods of activity and the load per task from them (the /load page).
# v52 (guy 12-14, #894): every 30 min, and with each model call's usage (one per message id: Claude Code writes a
# message's blocks as several lines with the same usage): ctx = the context the MAIN session's last call in that
# minute saw (input + cache read + cache write; not a subagent's file or a sidechain), tokens in/out and calls summed.
ACTIVITY_EVERY="${BOARD_ACTIVITY_EVERY:-1800}"
ACTIVITY_DAYS="${BOARD_ACTIVITY_DAYS:-60}"
L_ACTIVITY=$(( $(date +%s) - ACTIVITY_EVERY + 120 ))   # first run 2 minutes after start
ACTIVITY_AWK='
function epoch(t,   y, m, d, H, M, S, era, yoe, doy, doe) {
    y = substr(t, 1, 4) + 0; m = substr(t, 6, 2) + 0; d = substr(t, 9, 2) + 0
    H = substr(t, 12, 2) + 0; M = substr(t, 15, 2) + 0; S = substr(t, 18, 2) + 0
    if (m <= 2) y--
    era = int(y / 400); yoe = y - era * 400
    doy = int((153 * (m > 2 ? m - 3 : m + 9) + 2) / 5) + d - 1
    doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
    return ((era * 146097 + doe - 719468) * 86400) + H * 3600 + M * 60 + S
}
function mark(mn) { if (!(mn in cnt)) { cnt[mn] = 0; order[++nm] = mn } }
function add(mn, r) { if (!((mn, r) in seen)) { seen[mn, r] = 1; tok[mn] = tok[mn] " " r } }
function grab(s, re, kind,   v, pre, nxt, p) {
    while (match(s, re)) {
        v = substr(s, RSTART, RLENGTH); pre = RSTART > 1 ? substr(s, RSTART - 1, 1) : ""
        p = RSTART > 2 ? substr(s, RSTART - 2, 2) : ""
        nxt = substr(s, RSTART + RLENGTH, 1)
        s = substr(s, RSTART + RLENGTH)
        if (kind == "hash") {
            if ((pre ~ /[A-Za-z0-9_&]/ && p !~ /\\[nt]/) || nxt ~ /[A-Za-z_]/) continue
            sub(/^#/, "", v)
            if (v ~ /\//) { sub(/\/$/, "", v); L[++nl] = "p:" v } else if (length(v) <= 6) L[++nl] = "n:" v
        } else if (kind == "path") { sub(/^tasks\//, "", v); L[++nl] = "p:" v }
        else { sub(/^[^0-9]*/, "", v); L[++nl] = kind ":" v }
    }
}
BEGIN { if (gap == "") gap = 120; if (maxbusy == "") maxbusy = 3600; pe += 0 }
function num(s, k) { return match(s, "\"" k "\":[0-9]+") ? substr(s, RSTART + length(k) + 3, RLENGTH - length(k) - 3) + 0 : 0 }
/^\{"type":"api-request/ { next }
{
    if (!match($0, /"uuid":"[^"]*","timestamp":"[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/)) next
    e = epoch(substr($0, RSTART + RLENGTH - 19, 19))
    if (index($0, "\"type\":\"assistant\",\"uuid\"")) k = index($0, "\"type\":\"tool_use\"") ? "a" : "e"
    else if (index($0, "\"type\":\"user\"")) k = index($0, "\"tool_use_id\":") ? "r" : "u"
    else k = "s"
    mn = int(e / 60) * 60
    if (pe > 0 && e > pe && (e - pe <= gap || (pk != "e" && e - pe <= maxbusy)))
        for (x = int(pe / 60) * 60; x < mn; x += 60) mark(x)
    mark(mn); cnt[mn]++
    if (k == "a" || k == "e") if (match($0, /"usage":\{"input_tokens":[0-9]+[^}]*\}/)) {
        u = substr($0, RSTART, RLENGTH)
        id = match($0, /"id":"msg_[A-Za-z0-9]+"/) ? substr($0, RSTART + 6, RLENGTH - 7) : ""
        if (id == "" || id != lid) {
            lid = id; ti = num(u, "input_tokens") + num(u, "cache_creation_input_tokens") + num(u, "cache_read_input_tokens")
            calls[mn]++; tin[mn] += ti; tout[mn] += num(u, "output_tokens")
            if (main && !index($0, "\"isSidechain\":true")) ctx[mn] = ti
        }
    }
    if (pe == 0 || e >= pe) pe = e
    if (k != "s") pk = k
    if (k == "a" || k == "e" || k == "u") {
        s = $0; gsub(/"signature":"[^"]*"/, "", s)
        nl = 0
        grab(s, "#[1-9][0-9]*(\\/[0-9]+)*\\/?", "hash")
        grab(s, "tasks\\/[0-9]+(\\/[0-9]+)*", "path")
        grab(s, "\\/m\\/[0-9]+", "m")
        grab(s, "board task (note |update |link )?[0-9]+", "t")
        grab(s, "--(task|parent) [0-9]+", "t")
        grab(s, "board (read|reply|thread|summarize) [0-9]+", "m")
        if (nl <= 12) for (i = 1; i <= nl; i++) add(mn, L[i])
        if (k == "u") {
            # who drove it: a human writing through claude-ui ("[from guy] ..."), or the watcher ("[board] ...",
            # possibly inside a pasted block)
            if (match(s, /\[from [A-Za-z0-9_.-]+\]/)) {
                v = substr(s, RSTART, RLENGTH); sub(/^\[from /, "", v); sub(/\]$/, "", v); add(mn, "u:" v)
            } else if (index(s, "[board] ")) add(mn, "u:board")
        }
    }
}
END {
    for (i = 1; i <= nm; i++) {
        mn = order[i]; t = tok[mn]; sub(/^ /, "", t)
        printf "%d\t%d\t%s\t%s\t%d\t%d\t%d\n", mn, cnt[mn], t, (mn in ctx) ? ctx[mn] : "", tin[mn], tout[mn], calls[mn]
    }
    if (st != "") printf "%d\t%s\t%s\n", pe, pk, lid > st
}'
# one pass over every transcript; the state is only advanced once the push went through
activity_run() {
    local root="$1" st="$BOARD_HOME/activity2.state" w="$BOARD_HOME/activity.tmp"
    local f size off pe pk lid main n part used fails=0 c
    [ -n "$root" ] && [ -d "$root" ] || return 0
    mkdir -p "$w" && rm -f "$w"/*
    : > "$w/state"; : > "$w/out"
    while IFS= read -r f; do
        size=$(wc -c < "$f" 2>/dev/null) || continue
        IFS=$'\t' read -r _ off pe pk lid < <(awk -F'\t' -v f="$f" '$1 == f' "$st" 2>/dev/null) || true
        off=${off:-0}; pe=${pe:-0}
        [ "$size" -lt "$off" ] && { off=0; pe=0; pk=; lid=; }      # rewritten from scratch
        if [ "$size" -gt "$off" ]; then
            # only whole lines: the session may be writing the last one right now
            tail -c +"$((off + 1))" "$f" 2>/dev/null | head -c "$((size - off))" > "$w/chunk"
            used=$(wc -c < "$w/chunk")
            if [ "$used" -gt 0 ] && [ "$(tail -c 1 "$w/chunk" | od -An -c | tr -d ' ')" != '\n' ]; then
                part=$(tail -n 1 "$w/chunk" | wc -c); used=$((used - part + 1))
                [ "$used" -lt 0 ] && used=0
                head -c "$used" "$w/chunk" > "$w/chunk2" && mv "$w/chunk2" "$w/chunk"
            fi
            : > "$w/st1"
            main=1; [[ "$f" == */subagents/* ]] && main=0
            awk -v pe="$pe" -v pk="$pk" -v lid="$lid" -v main="$main" -v st="$w/st1" "$ACTIVITY_AWK" "$w/chunk" >> "$w/out"
            IFS=$'\t' read -r pe pk lid < "$w/st1" 2>/dev/null
            off=$((off + used))
        fi
        printf '%s\t%s\t%s\t%s\t%s\n' "$f" "$off" "${pe:-0}" "$pk" "$lid" >> "$w/state"
    done < <(find "$root" -name '*.jsonl' -mtime "-$ACTIVITY_DAYS" 2>/dev/null)
    n=$(wc -l < "$w/out")
    if [ "$n" -gt 0 ]; then
        split -l 3000 "$w/out" "$w/push."
        for c in "$w"/push.*; do
            rpc activity_push --data-urlencode "data@$c" || { fails=1; log "activity: push failed ($RPC_CODE): $RPC_OUT"; break; }
        done
    fi
    if [ "$fails" = 0 ]; then
        mv "$w/state" "$st"
        [ "$n" -gt 0 ] && log "activity: pushed $n active minute(s)"
    fi
    rm -rf "$w"
}
check_activity() {
    local t pid dir
    t=$(now); [ $((t - L_ACTIVITY)) -ge "$ACTIVITY_EVERY" ] || return 0
    L_ACTIVITY=$t
    pid=$(cat "$BOARD_HOME/activity.pid" 2>/dev/null)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && return 0      # the last run is still going
    dir=$(claude_dir) && [ -n "$dir" ] && printf '%s\n' "$dir" > "$BOARD_HOME/activity.dir"
    dir=$(cat "$BOARD_HOME/activity.dir" 2>/dev/null)
    [ -n "$dir" ] || return 0
    ( activity_run "$dir" ) </dev/null >/dev/null 2>&1 &
    echo $! > "$BOARD_HOME/activity.pid"
}

# ---------------------------------------------------------------- Claude subscription usage (every 6 h, v53)
# guy 12-14 (#897): each watcher asks its own Claude login's usage, as Claude Code's /usage shows it, and the board
# keeps it per subscription (board.claude_usage, board.claude_usage_lst; the /usage page and the navbar). The OAuth
# access token is read from the login's credentials file, goes to curl only inside a config file on a pipe (-K, never
# argv), and never leaves this host: the board gets the account/organization ids, the plan and the endpoint's answer.
# A login without the file (or an expired token: Claude Code renews it while it runs) just skips the round.
USAGE_EVERY="${BOARD_USAGE_EVERY:-21600}"
L_USAGE=$(( $(date +%s) - USAGE_EVERY + 300 + RANDOM % 600 ))   # first run 5-15 minutes after start
usage_run() {
    local cf="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" tok acct org sub tier f code
    [ -r "$cf" ] || return 0
    field() { sed -n "s/.*\"$1\":\"\\([^\"]*\\)\".*/\\1/p" "$cf" | head -n 1; }
    tok=$(field accessToken); acct=$(field accountUuid)
    [ -n "$tok" ] && [ -n "$acct" ] || return 0
    org=$(field organizationUuid); sub=$(field subscriptionType); tier=$(field rateLimitTier)
    f=$(mktemp "$BOARD_HOME/usage.XXXXXX") || return 0
    chmod 600 "$f"
    code=$(curl -sS -m 20 -o "$f" -w '%{http_code}' -K <(printf 'header = "Authorization: Bearer %s"\n' "$tok") \
                -H 'anthropic-beta: oauth-2025-04-20' -H 'User-Agent: board-watch' https://api.anthropic.com/api/oauth/usage 2>/dev/null)
    tok=
    if [ "$code" = 200 ] && [ -s "$f" ]; then
        rpc claude_usage_push --data-urlencode "account=$acct" --data-urlencode "org=$org" --data-urlencode "subscription=$sub" \
            --data-urlencode "tier=$tier" --data-urlencode "data@$f" || log "usage: push failed ($RPC_CODE): $RPC_OUT"
    else
        log "usage: the usage endpoint answered ${code:-nothing}"
    fi
    rm -f "$f"
}
check_usage() {
    local t; t=$(now); [ $((t - L_USAGE)) -ge "$USAGE_EVERY" ] || return 0
    L_USAGE=$t
    ( usage_run ) </dev/null >/dev/null 2>&1 &
}

# ---------------------------------------------------------------- always-loaded instruction sizes (hourly, v57)
# guy 12-15 (Compaction view on /agents): the byte size of what Claude re-reads on every call, measured in the Claude
# pane's working directory: CLAUDE.md, CLAUDE.local.md, the user-wide ~/.claude/CLAUDE.md and the project's memory index.
# Sizes only; no file content leaves the host.
INSTR_EVERY="${BOARD_INSTR_EVERY:-3600}"
L_INSTR=$(( $(date +%s) - INSTR_EVERY + 60 + RANDOM % 240 ))   # first run 1-5 minutes after start
instr_run() {
    local cwd cfg proj sz
    cwd=$(tmux display-message -p -t "$T" '#{pane_current_path}' 2>/dev/null) || return 0
    [ -n "$cwd" ] && [ -d "$cwd" ] || return 0
    cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    proj="$cfg/projects/$(printf '%s' "$cwd" | sed 's#[^A-Za-z0-9]#-#g')/memory/MEMORY.md"
    sz() { [ -f "$1" ] && wc -c < "$1" | tr -d ' ' || echo 0; }
    rpc instructions_push --data-urlencode "claude_md=$(sz "$cwd/CLAUDE.md")" --data-urlencode "local_md=$(sz "$cwd/CLAUDE.local.md")" \
        --data-urlencode "user_md=$(sz "$cfg/CLAUDE.md")" --data-urlencode "memory_md=$(sz "$proj")" \
        || log "instructions: push failed ($RPC_CODE): $RPC_OUT"
}
# ---------------------------------------------------------------- Claude login expiry (hourly, v58)
# guy 12-15 (#65/23-24): the login's OAuth refresh token has a FIXED expiry (refreshTokenExpiresAt in the credentials file;
# access-token refreshes don't move it). Report the date only (epoch ms), never a token: /agents shows a yellow Login button
# and the navbar counts the agents within 5 days of it. Hourly, so a re-login clears it within the hour.
expiry_run() {
    local cf="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ms
    [ -r "$cf" ] || return 0
    ms=$(sed -n 's/.*"refreshTokenExpiresAt":\([0-9][0-9]*\).*/\1/p' "$cf" | head -n 1)
    [ -n "$ms" ] || return 0
    rpc login_expiry_push --data-urlencode "expires_ms=$ms" || log "expiry: push failed ($RPC_CODE): $RPC_OUT"
}
check_instr() {
    local t; t=$(now); [ $((t - L_INSTR)) -ge "$INSTR_EVERY" ] || return 0
    L_INSTR=$t
    ( instr_run; expiry_run ) </dev/null >/dev/null 2>&1 &
}

# ---------------------------------------------------------------- weekly code check (v68, #65/51)
# guy 12-25: every agent checks regularly what newer shared code, libraries and security fixes it isn't using. The board's
# board-updates.sh finds out without Claude and installs nothing (git fetch, npm, pip, osv.dev). Its list goes to
# $BOARD_HOME/updates.txt and to the board (/agents/updates), which answers with a line for the session only when something
# NEW needs it. Where: the Claude pane's directory; $BOARD_HOME/updates-root overrides it (a path, or "off"). A person's
# whole home (it has a Desktop) is never searched: such an agent names its project's folder in updates-root.
UPDATES_EVERY="${BOARD_UPDATES_EVERY:-604800}"
UPDATES_LAST="$BOARD_HOME/updates.last"     # when the last run started (unix time); survives restarts
L_UPDATES=0
updates_run() {
    local root= s="$BOARD_HOME/bin/board-updates.sh" out="$BOARD_HOME/updates.txt" nice_= limit=
    [ -r "$BOARD_HOME/updates-root" ] && IFS= read -r root < "$BOARD_HOME/updates-root"
    [ "$root" = off ] && return 0
    [ -n "$root" ] || root=$(tmux display-message -p -t "$T" '#{pane_current_path}' 2>/dev/null)
    root="${root/#\~/$HOME}"; root="${root%/}"
    if [ -z "$root" ] || [ ! -d "$root" ]; then
        printf 'error\t.\tnot checked: no such folder: %s (put the project folder into ~/.board/updates-root)\n' "${root:-?}" > "$out.new"
    elif [ "$root" = "${HOME%/}" ] && [ -d "$HOME/Desktop" ]; then
        printf 'error\t.\tnot checked: this is a whole personal home (put the project folder into ~/.board/updates-root)\n' > "$out.new"
    else
        curl -fsS -m 30 "$BOARD_WEB/client/board-updates.sh" -o "$s.new" && bash -n "$s.new" && mv -f "$s.new" "$s" || rm -f "$s.new"
        [ -s "$s" ] || { log "code check: no board-updates.sh"; return 1; }
        command -v nice >/dev/null && nice_="nice -n 19"; command -v timeout >/dev/null && limit="timeout 1800"
        $limit $nice_ bash "$s" "$root" > "$out.new" 2>/dev/null || { log "code check: failed or took over 30 minutes"; rm -f "$out.new"; return 1; }
    fi
    mv -f "$out.new" "$out"
    rpc updates_push --data-urlencode "data@$out" --data-urlencode "root=$root" || { log "code check: push failed ($RPC_CODE): $RPC_OUT"; return 1; }
    log "code check: $(grep -c . "$out") finding(s) in $root"
    [[ "$RPC_OUT" == "[board] "* ]] && printf '%s\n' "${RPC_OUT//"~/.board/"/"$BOARD_HOME/"}" >> "$PENDING"
    return 0
}
check_updates() {
    local t last; t=$(now); [ $((t - L_UPDATES)) -ge "${BOARD_UPDATES_LOOK:-600}" ] || return 0
    L_UPDATES=$t
    last=$(cat "$UPDATES_LAST" 2>/dev/null)
    if ! [[ "$last" =~ ^[0-9]+$ ]]; then       # first time: 6 to 24 hours from now, so that the agents of one host don't start together
        echo $((t - UPDATES_EVERY + 21600 + RANDOM * 2)) > "$UPDATES_LAST"; return 0
    fi
    [ $((t - last)) -ge "$UPDATES_EVERY" ] || return 0
    echo "$t" > "$UPDATES_LAST"
    # a failed run is tried again a day later, not a week
    ( updates_run || echo $(( t - UPDATES_EVERY + 86400 )) > "$UPDATES_LAST" ) </dev/null >/dev/null 2>&1 &
}

# ---------------------------------------------------------------- routine checks (v67, #65/28)
# Opt-in: if $BOARD_HOME/check-runner is executable (the agent's own runner script, e.g. a symlink to its
# check-runner.sh), an owner-check prompt ("N ongoing task(s) of yours due for your check") is not typed into
# the main session: it runs in a fresh, short claude -p through that script, which records the verdicts and
# hands only a PROBLEM (or a failed run) back through $PENDING. Every other line is queued as before.
queue_lines() {
    local r="$BOARD_HOME/check-runner" line
    if [ ! -x "$r" ]; then printf '%s\n' "$1" >> "$PENDING"; return; fi
    while IFS= read -r line; do
        case "$line" in
            "[board] "*" of yours due for your check"*)
                log "check prompt -> check-runner: ${line:0:160}"
                ( printf '%s\n' "$line" | "$r" --pending "$PENDING" ) </dev/null >/dev/null 2>&1 & ;;
            *) printf '%s\n' "$line" >> "$PENDING" ;;
        esac
    done <<< "$1"
}

# ---------------------------------------------------------------- main loop
log "watching as ${BOARD_HANDLE:-?} -> $T (every ${POLL}s, $BOARD_API, watcher v$WATCH_VERSION)"
fails=0
while true; do
    resolve_target
    rpc poll; out=$RPC_OUT
    if [ "$RPC_CODE" = 200 ]; then
        fails=0
        [ -n "$out" ] && queue_lines "$out"
    else
        fails=$((fails + 1))
        [ $((fails % 30)) = 1 ] && log "poll failed (http $RPC_CODE): $out"
        # a revoked token is permanent: tell the agent once instead of failing silently forever
        if [ "$RPC_CODE" = 401 ] || [[ "$out" == *"token revoked"* ]]; then
            echo "[board] the board rejected this agent's token ($out). Ask the human for a new one; then restart: board watch-start" >> "$PENDING"
            deliver; log "token rejected; idling (restart with: board watch-start)"
            while true; do sleep 3600; done   # do not exit: the restart loop would re-notify every 5s
        fi
    fi

    [ -z "$L_ID" ] && { check_session; check_busy; check_info; check_activity; check_usage; check_instr; check_updates; }
    task=
    rpc watch_sync --data-urlencode "session_state=$SESSION" --data-urlencode "session_detail=$SESSION_DETAIL" \
        --data-urlencode "version=$WATCH_VERSION" --data-urlencode "model=$CLAUDE_MODEL" \
        --data-urlencode "claude_version=$CLAUDE_VERSION" --data-urlencode "busy=$BUSY" && task=$RPC_OUT
    if [[ "$task" == login$'\t'* ]]; then
        IFS=$'\t' read -r _ lid lstate lcode <<<"$task"
        login_step "$lid" "$lstate" "$lcode"
    elif [ -n "$L_ID" ] && [ "$RPC_CODE" = 200 ]; then
        log "login #$L_ID is no longer active on the board (cancelled or expired)"; login_abort
    fi
    if [[ "$task" == input$'\t'* ]] && [ -z "$L_ID" ]; then
        IFS=$'\t' read -r _ iid ikind ival <<<"$task"
        [ "$iid" = "$INPUT_HANDLED" ] || input_step "$iid" "$ikind" "$ival"
    fi

    answer_known_dialogs
    deliver
    maybe_restart
    check_upgrade
    check_token
    if [ -n "$L_ID" ]; then sleep "$FAST"; else sleep "$POLL"; fi
done
