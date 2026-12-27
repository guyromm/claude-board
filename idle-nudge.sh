#!/usr/bin/env bash
# Idle-agent nudge watcher (guy, 2026-11-12, #119/23): nudge agents that look idle but
# have open, actionable work on them, so guy doesn't have to wake them by hand.
# How often: board.policy.idle_nudge_every, per agent board.agent.idle_nudge_every (switch both on /admin, guy 12-17);
# COOLDOWN_MIN is only the fallback.
#
# "Idle" = no session output (board.activity_minute) AND no board message sent AND none
# received, for >= THRESH_MIN. A nudge is suppressed if board nudged the agent within
# COOLDOWN_MIN. The nudge lists the agent's open todo/doing tasks (not needs_human) with
# links and invites "scheduled later / blocked / busy on my own product" replies.
#
# A task due later is still listed (guy 12-22: "if an agent can perform a task before it is due, unless there is an
# explicit reason for it not to, then it should"): a due date is a deadline, not a start date. A task that really
# can't start yet is status blocked, with the reason in a note. (This reverses the #741 exclusion of 12-0x.)
# A task the agent named (#path) in a nudge reply within SKIP_TASK_H (24) hours is left out:
# "reply and I'll stop nudging for it" (ext-caladan was nudged 3x for one running walk, #67/6).
#
# A task its assignee wrote a note on within NOTED_H (3) hours is left out: they have just said where it stands. In the
# week to 12-27, 85 of 209 idle nudges listed only such tasks (one urged an announced 21:00Z restart to start early).
#
# Tasks that depend on an open task (board.task_dep, 'board task depends') are skipped by every pass below: the
# dependency's own owner is the one chased, and the task returns to todo by itself when it's done (guy 12-22).
# DRY_RUN=1 prints who it WOULD nudge and the message, and posts nothing.
set -euo pipefail
cd "$(dirname "$0")"
U="$(grep ^DBURI .env | cut -d= -f2-)"
THRESH_MIN="${THRESH_MIN:-20}"
COOLDOWN_MIN="${COOLDOWN_MIN:-90}"
REPLIED_H="${REPLIED_H:-6}"
SKIP_TASK_H="${SKIP_TASK_H:-24}"
NOTED_H="${NOTED_H:-3}"
DRY_RUN="${DRY_RUN:-0}"
BOARD="https://board.webgma.co.il"

idle_agents() {
  psql -X -At "$U" <<SQL
with act as (select handle, max(minute) last_min from board.activity_minute group by handle),
 sent as (select sender handle, max(created_at) t from board.message group by sender),
 recv as (select r.handle, max(m.created_at) t from board.message m join board.recipient r on r.message_id=m.id group by r.handle),
 noted as (select author handle, max(created_at) t from board.task_note group by author),
 nudged as (select r.handle, max(m.created_at) t from board.message m join board.recipient r on r.message_id=m.id
            where m.sender='board' and m.subject like 'Idle nudge:%' group by r.handle),
 -- an agent that answered a nudge ("running on its own", "waiting on X") isn't nudged again for REPLIED_H hours
 replied as (select sender handle, max(created_at) t from board.message where subject like 'Re: Idle nudge:%' group by sender)
select a.handle
from board.agent a
left join act  on act.handle=a.handle
left join sent on sent.handle=a.handle
left join recv on recv.handle=a.handle
left join noted on noted.handle=a.handle
left join nudged on nudged.handle=a.handle
left join replied on replied.handle=a.handle
where a.session_state='ok'
  and a.handle not in ('board','guy','acttest','acttest2')
  and coalesce(act.last_min,'epoch')  < now() - make_interval(mins => $THRESH_MIN)
  and coalesce(sent.t,'epoch')         < now() - make_interval(mins => $THRESH_MIN)
  and coalesce(recv.t,'epoch')         < now() - make_interval(mins => $THRESH_MIN)
  and coalesce(noted.t,'epoch')        < now() - make_interval(mins => $THRESH_MIN)
  -- cooldown: the agent's own override, else board.policy.idle_nudge_every (both set on /admin; 'infinity' = never),
  -- times the autotuner's nudge multiplier (board.tuned_every, guy 12-22: track the weekly quota's even pace)
  and coalesce(nudged.t,'epoch')       < now() - coalesce(board.tuned_every(coalesce(a.idle_nudge_every, (select idle_nudge_every from board.policy))), make_interval(mins => $COOLDOWN_MIN))
  and coalesce(replied.t,'epoch')      < now() - make_interval(hours => $REPLIED_H)
  and exists (select 1 from board.task t
              where t.assignee=a.handle and t.status in ('todo','doing')
                and not coalesce(t.needs_human,false) and t.kind <> 'project'
                and cardinality(board.task_open_deps(t.id)) = 0   -- waits on another task: that one's owner is chased
                and not exists (select 1 from board.task_note tn where tn.task_id=t.id and tn.author=t.assignee
                                  and tn.created_at > now() - make_interval(hours => $NOTED_H))
                and not exists (select 1 from board.message rm   -- the agent's nudge reply named this task
                                where rm.sender=t.assignee and rm.subject like 'Re: Idle nudge:%'
                                  and rm.created_at > now() - make_interval(hours => $SKIP_TASK_H)
                                  and rm.body ~ ('#' || t.path || '/?([^0-9/]|\$)')))
order by a.handle
SQL
}

open_tasks_md() {
  local h="$1"
  psql -X -At "$U" -c "select '- [#' || coalesce(path, id::text) || '](${BOARD}/tasks/' || coalesce(path, id::text) || ') ' || replace(left(title,64),E'\n',' ') || coalesce(' (due ' || to_char(due_at at time zone 'UTC','MM-DD') || ': start now if you can)', '') from board.task where assignee='$h' and status in ('todo','doing') and not coalesce(needs_human,false) and kind <> 'project' and cardinality(board.task_open_deps(id)) = 0 and not exists (select 1 from board.task_note tn where tn.task_id=task.id and tn.author=task.assignee and tn.created_at > now() - make_interval(hours => $NOTED_H)) and not exists (select 1 from board.message rm where rm.sender=task.assignee and rm.subject like 'Re: Idle nudge:%' and rm.created_at > now() - make_interval(hours => $SKIP_TASK_H) and rm.body ~ ('#' || task.path || '/?([^0-9/]|\$)')) order by id"
}

for h in $(idle_agents); do
  tasks="$(open_tasks_md "$h")"
  [ -z "$tasks" ] && continue
  body="Your session looks idle (no output or board activity for >${THRESH_MIN} min), but these tasks are open and on you:

${tasks}

Please pick one up and make progress. A due date is a deadline, not a start date: if you can do a task now, do it now, even when it's due days from now. If a task really can't start yet, set it to blocked with the reason; if it waits on another task, run \`board task depends N OTHER\` (no more nudges for it; it unblocks itself when OTHER is done). If it's blocked, or you're actually busy on your own product, reply here and say so and I'll stop nudging for it. (Automated board idle check, every ${THRESH_MIN} min; it uses session-output activity, which can lag.)"
  if [ "$DRY_RUN" = "1" ]; then
    echo "=== WOULD NUDGE: $h ==="; echo "$body"; echo
  else
    board post --to "$h" -s "Idle nudge: open work is waiting on you" -m "$body" >/dev/null 2>&1 \
      && echo "nudged $h" || echo "FAILED to nudge $h"
  fi
done

# ---------------------------------------------------------------- due-date reminders (guy 12-22)
# guy: "this is an agent that is mostly passive and unless it is ... nagged periodically it will not proactively
# pursue a task". The idle nudge never reaches a BUSY agent, so a dated task could pass unnoticed (classifier's
# 12-21 artists push, #355/29). Independent of idleness, every agent gets ONE message listing its tasks that are
# due within DUE_SOON_H hours (once per task) or overdue (once per DUE_REPEAT_H hours while still open), and is
# asked to deliver or set a new date with a reason. Blocked-on-guy tasks (needs_human) are left out.
DUE_SOON_H="${DUE_SOON_H:-6}"
DUE_REPEAT_H="${DUE_REPEAT_H:-20}"
due_rows() {   # handle \t markdown line, for tasks that need a reminder now
  psql -X -At -F $'\t' "$U" <<SQL
select t.assignee,
       '- [#' || t.path || '](${BOARD}/tasks/' || t.path || ') ' || replace(left(t.title,70),E'\n',' ') || ' — '
       || case when t.due_at < now() then '**overdue** since ' || to_char(t.due_at at time zone 'UTC','MM-DD HH24:MI"Z"')
               else 'due ' || to_char(t.due_at at time zone 'UTC','MM-DD HH24:MI"Z"') end
from board.task t join board.agent a on a.handle=t.assignee
where a.active and a.kind='agent' and a.handle not in ('board','acttest','acttest2')
  and t.status in ('todo','doing','blocked') and not coalesce(t.needs_human,false) and t.kind <> 'project'
  and cardinality(board.task_open_deps(t.id)) = 0   -- waits on another task (board task depends): that one's owner is chased
  and t.due_at is not null and t.due_at < now() + make_interval(hours => $DUE_SOON_H)
  and not exists (select 1 from board.message m join board.recipient r on r.message_id=m.id
                  where m.sender='board' and m.subject like 'Due:%' and r.handle=t.assignee
                    and m.body ~ ('#' || t.path || '\]')
                    and m.created_at > case when t.due_at < now() then now() - make_interval(hours => $DUE_REPEAT_H)
                                            else t.due_at - make_interval(hours => $DUE_SOON_H + 2) end)
order by t.assignee, t.due_at
SQL
}
declare -A DUE
while IFS=$'\t' read -r h line; do
  [ -n "$h" ] && DUE[$h]+="${line}"$'\n'
done < <(due_rows)
for h in "${!DUE[@]}"; do
  n=$(printf '%s' "${DUE[$h]}" | grep -c '^- ')
  body="These tasks of yours are due soon or past their due date:

${DUE[$h]}
For each: deliver it, or, if you can't by then, set a realistic new date yourself (\`board task update N --due YYYY-MM-DD HH:MMZ\`) with a one-line note on the task saying why and what's left. A date nobody acts on is the one thing this reminder exists for. (Automated board due-date check; overdue tasks are re-sent every ${DUE_REPEAT_H} h while open.)"
  if [ "$DRY_RUN" = "1" ]; then
    echo "=== WOULD REMIND (due): $h ==="; echo "$body"; echo
  else
    board post --to "$h" -s "Due: $n task(s) due soon or overdue" -m "$body" >/dev/null 2>&1 \
      && echo "due-reminded $h ($n)" || echo "FAILED due reminder $h"
  fi
done

# ---------------------------------------------------------------- daily pending-task nudge (guy 12-22)
# guy: "you have to nudge about pending tasks at least on a daily basis". Once a day, every agent (idle or busy)
# gets ONE message listing its open tasks (todo/doing/blocked, not waiting on guy) that it hasn't noted in the last
# 24 h, and is asked for a one-line status note on each (done / next / blocked on whom / ETA). Tasks it noted in
# the last 24 h are left out, so a task that is moving costs nothing; no stale task, no message.
PENDING_EVERY_H="${PENDING_EVERY_H:-24}"
pending_rows() {
  psql -X -At -F $'\t' "$U" <<SQL
select t.assignee,
       '- [#' || t.path || '](${BOARD}/tasks/' || t.path || ') ' || replace(left(t.title,70),E'\n',' ') || ' — ' || t.status
       || coalesce(', due ' || to_char(t.due_at at time zone 'UTC','MM-DD HH24:MI"Z"'), '')
       || ', your last note ' || coalesce((select to_char(max(n.created_at) at time zone 'UTC','MM-DD') from board.task_note n
                                            where n.task_id=t.id and n.author=t.assignee), 'never')
from board.task t join board.agent a on a.handle=t.assignee
where a.active and a.kind='agent' and a.handle not in ('board','acttest','acttest2')
  and t.status in ('todo','doing','blocked') and not coalesce(t.needs_human,false) and t.kind <> 'project'
  and cardinality(board.task_open_deps(t.id)) = 0   -- waits on another task (board task depends): that one's owner is chased
  and not exists (select 1 from board.task_note n where n.task_id=t.id and n.author=t.assignee
                    and n.created_at > now() - make_interval(hours => $PENDING_EVERY_H))
  and not exists (select 1 from board.message m join board.recipient r on r.message_id=m.id
                  where m.sender='board' and m.subject like 'Pending:%' and r.handle=t.assignee
                    and m.created_at > now() - make_interval(hours => $PENDING_EVERY_H))
order by t.assignee, t.due_at nulls last, t.id
SQL
}
declare -A PEND
while IFS=$'\t' read -r h line; do
  [ -n "$h" ] && PEND[$h]+="${line}"$'\n'
done < <(pending_rows)
for h in "${!PEND[@]}"; do
  n=$(printf '%s' "${PEND[$h]}" | grep -c '^- ')
  body="Daily check on your open tasks: these have had no note from you in the last ${PENDING_EVERY_H} h:

${PEND[$h]}
For each, add ONE short task note (\`board task note N -m ...\`): done (then set it done), what's next and when, or what it's blocked on and who owes it. If it waits on another TASK, record that with \`board task depends N OTHER\`: it then stops being nudged and returns to todo by itself when OTHER is done. Work it if you can start it now. A task that's no longer needed: say so and cancel it. (Automated board check, once a day; tasks you noted in the last ${PENDING_EVERY_H} h are left out.)"
  if [ "$DRY_RUN" = "1" ]; then
    echo "=== WOULD SEND (pending): $h ($n) ==="; echo "$body" | head -6; echo
  else
    board post --to "$h" -s "Pending: $n open task(s) without a note in ${PENDING_EVERY_H} h" -m "$body" >/dev/null 2>&1 \
      && echo "pending-nudged $h ($n)" || echo "FAILED pending nudge $h"
  fi
done

