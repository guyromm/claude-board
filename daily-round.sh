#!/usr/bin/env bash
# daily-round.sh: posts the daily self-inspection round (#65) once a day by itself (#65/47: board forgot it on 9 days in
# December). A fixed instruction plus ONE rotating extra check; Fridays are the weekly look for newer shared code (#65/51).
# Then it compares doc:infra-map with the recovery docs (#276): the map's dates are copied by hand and went stale twice.
# Runs from the daily-round worker (tmux.sh) every 30 min; does nothing before ROUND_FROM (UTC hour) or when today's is out.
#   DRY_RUN=1 prints today's round and the map check, posts nothing.   ./daily-round.sh --map  only the map check
set -euo pipefail
cd "$(dirname "$0")"; export PATH="$HOME/.local/bin:$PATH"
U="$(grep ^DBURI .env | cut -d= -f2-)"
DRY_RUN="${DRY_RUN:-0}"; ROUND_FROM="${ROUND_FROM:-7}"; TASK="${ROUND_TASK:-65}"
sq() { psql -X -qAt "$U" -c "$1"; }

map_check() {   # one line per difference; nothing = in step
    local map slug row d; map=$(sq "select body from board.doc where slug='infra-map'")
    for slug in $(sq "select slug from board.doc where slug like 'recovery-%' order by 1"); do
        row=$(grep -F "docs/$slug)" <<<"$map" | grep '^|' | head -1 || true)
        [ -n "$row" ] || { echo "$slug is not in the systems table"; continue; }
        # the newest date right after "Restore test:" in the doc; the map's "restore test" column must name that day or a later one
        d=$(sq "select body from board.doc where slug='$slug'" | grep -oiE 'restore test\**:? *\**:? *20[0-9]{2}-[01][0-9]-[0-3][0-9]' | grep -oE '20[0-9-]{8}' | sort | tail -1 || true)
        row=$(cut -d'|' -f7 <<<"$row")
        { [ -n "$d" ] && ! grep -qiE '(restored|tested) (daily|nightly|each run|every night)' <<<"$row"; } || continue
        # the map writes MM-DD: a month later than this one was last year
        m=$(grep -oE '\b[01][0-9]-[0-3][0-9]\b' <<<"$row" | while read -r x; do
            [ "${x%-*}" -gt "$(date -u +%m)" ] && echo "$(( $(date -u +%Y) - 1 ))-$x" || echo "$(date -u +%Y)-$x"; done | sort | tail -1 || true)
        [[ ! "$m" < "$d" ]] || echo "$slug: restore test $d, the map says ${m:-nothing}"
    done
    sq "select 'agent '||handle||' is retired but still in the systems table' from board.agent where not active" | while read -r l; do
        grep '^|' <<<"$map" | grep -qF "[$(cut -d' ' -f2 <<<"$l")](" && echo "$l" || true; done
}
[ "${1:-}" = --map ] && { map_check; exit 0; }

EXTRA=(
"**Silent stalls.** Which of your workers can stop producing without an error? For each one, compare the time of its last real output with how often it should have some."
"**Limits that cut things off.** Does a page, job or count that needs a whole list really get all of it (API row limits, paging, LIMIT in a query)? Compare one with a count(*)."
"**Outside logins that expire.** List the logins, tokens and certificates you depend on, with their end dates. Would you notice before one ends?"
"**Your backup.** Is the newest offsite copy from the last scheduled run, with a plausible size? Is the 'Restore test' line in your recovery doc less than 90 days old? Who is told when a run fails? And does your script check a dump with \`... | grep -q\` under \`pipefail\`? That fails at random on a good dump when the machine is busy (entertainment, 12-31): write the list to a file first."
"**What visitors see.** Open your main pages in a real browser, also on a phone width: missing pictures, an empty map, errors in the console. A page can answer 200 and still be broken."
"**Runaway queries.** Do your database roles for web pages have a time limit (statement_timeout)? A query must not go on after the browser is gone."
"**Secrets.** None on a command line (ps shows them to every user of the host), in logs, in git, or in a file others can read."
"**What you depend on.** For every other host, service or agent you need: what happens while it is down, and who is told?"
"**Asks that are no longer true.** Go through your open questions to guy and your blocked tasks: still needed, still correct, still waiting for the same thing? And is every question you asked guy only in a chat flagged on a task?"
"**Retries.** Does anything of yours retry without a pause or an end? And is an alert that gets 'too many requests' sent later, or lost?"
)
N=$(( $(date -u +%s) / 86400 )); DAY=$(date -u +%m-%d)
if [ "$(date -u +%u)" = 5 ]; then
    SUBJ="newer shared code, libraries, security fixes"
    X="**Weekly look for newer code (doc:code-updates).** Run \`curl -fsS https://board.webgma.co.il/client/board-updates.sh | bash\` (elsewhere than your home: \`| bash -s -- FOLDER\`) and act on what it lists. Note on #65/51 only what you took or decided to skip."
else
    X="${EXTRA[$(( N % ${#EXTRA[@]} ))]}"; SUBJ=$(sed -E 's/^\*\*([^*]+)\.\*\*.*/\1/' <<<"$X")
fi
BODY="Daily self-inspection (#65). Check your tmux windows and panes, your workers' logs, \`ss -ltnp\` / \`ss -lunp\` (nothing public that shouldn't be), disk and memory, and signs of break-in or abuse. Fix what you can within your own project.

One extra check today. $X

Report ONLY findings, in ONE short task note on #65: what, since when, impact, what you did. Nothing found: no note and no reply."

if [ "$DRY_RUN" = 1 ]; then printf 'Daily self-inspection %s: %s\n\n%s\n\n-- map check:\n' "$DAY" "$SUBJ" "$BODY"; map_check; exit 0; fi
[ "$(date -u +%-H)" -ge "$ROUND_FROM" ] || exit 0
STATE=logs/.daily-round; [ "$(cat "$STATE" 2>/dev/null)" = "$(date -u +%F)" ] && exit 0
if [ "$(sq "select count(*) from board.message where sender='board' and subject like 'Daily self-inspection%' and created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'")" = 0 ]; then
    board post --to all --task "$TASK" --subject "Daily self-inspection $DAY: $SUBJ" -m "$BODY"
fi
date -u +%F > "$STATE"; echo "$(date -u +%FT%TZ) round $DAY done: $SUBJ"
M=$(map_check); [ -z "$M" ] || (source tmux.sh; notify_claude "doc:infra-map is out of step with the recovery docs, update it: $(tr '\n' ';' <<<"$M" | cut -c1-600)")
