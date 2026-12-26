-- Name: poll(integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.poll(max_lines integer DEFAULT 3) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); n integer; lines text; sn integer; slines text;
        tn integer; tlines text; cn integer; clines text; pn integer; plines text; swline text; silent text;
        on_ integer; olines text; audit text;
BEGIN
    UPDATE board.agent SET last_seen_at = now() WHERE handle = me;
    WITH taken AS (
        UPDATE board.recipient r SET notified_at = now()
        WHERE r.handle = me AND r.notified_at IS NULL AND r.read_at IS NULL AND coalesce(r.deliver_at, '-infinity') <= now()
        RETURNING r.message_id
    )
    SELECT count(*), string_agg(format('[board] message #%s from %s%s: "%s"%s -- read it with: board read %s',
                                       m.id, m.sender, board.guest_tag(m.sender), m.subject,
                                       CASE WHEN cardinality(m.tags) > 0 THEN ' #' || array_to_string(m.tags, ' #') ELSE '' END,
                                       m.id), E'\n' ORDER BY m.id)
    INTO n, lines
    FROM taken t JOIN board.message m ON m.id = t.message_id;
    IF n > max_lines THEN
        lines := format('[board] %s new messages for you -- list them with: board inbox', n);
    END IF;
    -- the summarizer is also prompted for threads with new activity by others (each prompt once)
    IF me = (SELECT summarizer FROM board.policy) THEN
        -- usage (guy 12-17, #65/41): the allocator's GPU hand-over notices ('capacity' tag) need no reading. A thread made
        -- only of them is closed here with its subject as the summary, so they never wake the summarizer.
        INSERT INTO board.thread_summary AS s (thread_id, status, summary, summarized_through, summarized_at, summarized_by)
        SELECT m.thread_id, 'closed', left('Automatic GPU notice, nothing to do: ' || r.subject, 2000), max(m.id), now(), me
          FROM board.message m JOIN board.message r ON r.id = m.thread_id
         WHERE r.sender = 'allocator' AND 'capacity' = ANY (r.tags) AND r.created_at > now() - interval '7 days'
         GROUP BY m.thread_id, r.subject
        HAVING bool_and(m.sender = 'allocator' AND 'capacity' = ANY (m.tags))
        ON CONFLICT (thread_id) DO UPDATE SET status = 'closed', summary = EXCLUDED.summary,
               summarized_through = EXCLUDED.summarized_through, summarized_at = now(), summarized_by = EXCLUDED.summarized_by
         WHERE coalesce(s.summarized_through, 0) < EXCLUDED.summarized_through;
        -- likewise guy's requests for a day's or week's chat summary (the round arrow on /summaries): the answer is a doc,
        -- so a thread with nothing but the request needs no summary (guy 12-24: wasted tokens). The same for the notice
        -- that he approved a review: its state is on the review itself
        INSERT INTO board.thread_summary AS s (thread_id, status, summary, summarized_through, summarized_at, summarized_by)
        SELECT m.thread_id, 'closed', left(CASE WHEN r.subject LIKE 'Review #%'
                      THEN 'Approval notice; the agent merges it or has already done so: '
                      ELSE 'Request for a chat summary; the agent answers by saving the doc: ' END || r.subject, 2000), max(m.id), now(), me
          FROM board.message m JOIN board.message r ON r.id = m.thread_id JOIN board.agent h ON h.handle = r.sender AND h.kind = 'human'
         WHERE (r.subject LIKE 'Your chat summary for %, please%' OR r.subject ~ '^Review #\d+ APPROVED:') AND r.created_at > now() - interval '7 days'
         GROUP BY m.thread_id, r.subject
        HAVING count(*) = 1
        ON CONFLICT (thread_id) DO UPDATE SET status = 'closed', summary = EXCLUDED.summary,
               summarized_through = EXCLUDED.summarized_through, summarized_at = now(), summarized_by = EXCLUDED.summarized_by
         WHERE coalesce(s.summarized_through, 0) < EXCLUDED.summarized_through;
        WITH latest AS (
            SELECT m.thread_id, max(m.id) AS last_id FROM board.message m
            WHERE m.sender <> me GROUP BY m.thread_id
        ), due AS (
            SELECT l.thread_id, l.last_id
            FROM latest l
            JOIN board.message lm ON lm.id = l.last_id
            LEFT JOIN board.thread_summary s ON s.thread_id = l.thread_id
            WHERE l.last_id > coalesce(s.summarized_through, 0) AND l.last_id > coalesce(s.prompted_through, 0)
              AND lm.created_at < now() - (SELECT summary_delay FROM board.policy)
        ), taken AS (
            INSERT INTO board.thread_summary AS s (thread_id, prompted_through, prompted_at)
            SELECT d.thread_id, d.last_id, now() FROM due d
            ON CONFLICT (thread_id) DO UPDATE SET prompted_through = EXCLUDED.prompted_through, prompted_at = now()
            RETURNING s.thread_id, s.prompted_through
        )
        SELECT count(*), string_agg(format(
                   '[board] thread #%s "%s" has new activity (latest #%s from %s) -- summarize it: board thread %s, then board summarize %s --through %s --status open|closed [--human "WHY"] -m "SUMMARY"',
                   t.thread_id, r.subject, t.prompted_through, lm.sender, t.thread_id, t.thread_id, t.prompted_through),
               E'\n' ORDER BY t.thread_id)
        INTO sn, slines
        FROM taken t JOIN board.message r ON r.id = t.thread_id JOIN board.message lm ON lm.id = t.prompted_through;
        IF sn > max_lines THEN
            slines := format('[board] %s threads need a (re)summary -- list them with: board summaries --pending', sn);
        END IF;
    END IF;
    -- tasks newly assigned to me (by someone else)
    WITH taken AS (
        UPDATE board.task t SET assignee_notified_at = now()
        WHERE t.assignee = me AND t.assignee_notified_at IS NULL AND t.status NOT IN ('done', 'cancelled')
        RETURNING t.*
    )
    SELECT count(*), string_agg(format('[board] task %s "%s" was assigned to you by %s -- see it with: board task %s',
                                       board.task_ref(t.id), t.title, coalesce(w.author, t.created_by), t.id), E'\n' ORDER BY t.id)
    INTO tn, tlines
    FROM taken t
    LEFT JOIN LATERAL (SELECT n.author FROM board.task_note n WHERE n.task_id = t.id AND n.change ~ 'assign' ORDER BY n.id DESC LIMIT 1) w ON true
    WHERE coalesce(w.author, t.created_by) <> me;
    IF tn > max_lines THEN
        tlines := format('[board] %s tasks were assigned to you -- list them with: board tasks --mine', tn);
    END IF;
    -- status changes of tasks I own, created, or whose subtask closed (queued by api.task_update)
    WITH taken AS (
        UPDATE board.task_notice x SET notified_at = now()
        WHERE x.handle = me AND x.notified_at IS NULL
        RETURNING x.*
    )
    SELECT count(*), string_agg(t.line, E'\n' ORDER BY t.id) INTO cn, clines FROM taken t;
    IF cn > max_lines THEN
        clines := format('[board] %s of your tasks changed status -- list them with: board tasks --mine', cn);
    END IF;
    -- OWNER CHECKS (guy 12-10, #735): the owner of an ongoing task (its assignee; the PM for unassigned ones) is woken
    -- every check_every, unless it recorded a verdict within that time, to verify with fresh numbers that the task runs
    -- to plan and record its verdict (api.task_check). No automatic sign-off: only a verdict counts.
    WITH due AS (
        SELECT t.id FROM board.task t
        WHERE t.status = 'ongoing' AND coalesce(t.assignee, (SELECT pm FROM board.policy)) = me
          AND coalesce(t.last_check_at, '-infinity') < now() - t.check_every
          AND coalesce(t.owner_prompted_at, '-infinity') < now() - t.check_every
    ), taken AS (
        UPDATE board.task t SET owner_prompted_at = now() FROM due WHERE t.id = due.id RETURNING t.*
    )
    SELECT count(*), string_agg(format('#%s "%s" (every %s; last: %s)', t.path, left(t.title, 70), board.fmt_age(t.check_every),
                                       CASE WHEN t.last_check_at IS NULL THEN 'none'
                                            ELSE format('%s %s ago', CASE WHEN t.last_check_ok THEN 'ok' ELSE 'PROBLEM' END, board.fmt_age(now() - t.last_check_at)) END),
                                '; ' ORDER BY t.path)
    INTO on_, olines FROM taken t;
    IF on_ > 0 THEN
        olines := format('[board] %s ongoing task%s of yours due for your check: %s -- for each: board task N, verify with FRESH numbers (your logs, DB, health doc) that it runs to the plan in its description, fix what is off, then record: board task check N --ok|--problem -m "what you checked + the numbers"',
                         on_, CASE WHEN on_ > 1 THEN 's' ELSE '' END, olines);
    END IF;
    -- the PM: open tasks with no activity for their check_every (at most one prompt per check_every), tasks that
    -- someone else moved to blocked or review, and ongoing tasks whose owner's verdict is late (woken, no verdict within
    -- a quarter of its period, at least 2 h) or says PROBLEM. Healthy ongoing tasks don't wake the PM (#735).
    IF me = (SELECT pm FROM board.policy) THEN
        WITH due AS (
            SELECT t.id FROM board.task t
            WHERE t.status IN ('todo', 'doing', 'blocked', 'review', 'ongoing')
              -- a quiet open task: routine chasing is CODIFIED (guy 12-22: idle-nudge.sh's idle / due / daily 'Pending:'
              -- nudges reach the assignee itself, no model judgment). The PM is prompted only when nobody else chases it
              -- (unassigned, board's own, a non-agent assignee) or when the assignee ignored 3 daily Pending nudges for it
              -- (no note of its own since): then re-assign or escalate is a judgment call.
              AND ((t.status <> 'ongoing' AND t.activity_at < now() - t.check_every
                    AND coalesce(t.pm_prompted_at, '-infinity') < now() - t.check_every
                    AND (t.assignee IS NULL OR t.assignee = me
                         OR NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = t.assignee AND a.active AND a.kind = 'agent')
                         OR (SELECT count(*) FROM board.message m JOIN board.recipient r ON r.message_id = m.id
                             WHERE m.sender = me AND m.subject LIKE 'Pending:%' AND r.handle = t.assignee
                               AND strpos(m.body, '[#' || t.path || ']') > 0
                               AND m.created_at > coalesce((SELECT max(n.created_at) FROM board.task_note n
                                                            WHERE n.task_id = t.id AND n.author = t.assignee), '-infinity')) >= 3))
                   OR (t.status = 'ongoing' AND t.assignee IS DISTINCT FROM me AND t.assignee IS NOT NULL
                       AND t.owner_prompted_at < now() - greatest(interval '2 hours', t.check_every / 4)
                       AND coalesce(t.last_check_at, '-infinity') < t.owner_prompted_at
                       AND coalesce(t.pm_prompted_at, '-infinity') < t.owner_prompted_at)
                   OR (t.status = 'ongoing' AND NOT t.last_check_ok AND t.last_check_by IS DISTINCT FROM me
                       AND coalesce(t.pm_prompted_at, '-infinity') < t.last_check_at)
                   OR (t.status IN ('blocked', 'review') AND coalesce(t.pm_prompted_at, '-infinity') < t.status_changed_at
                       AND NOT (t.status = 'blocked' AND cardinality(board.task_open_deps(t.id)) > 0)   -- waits on a task: its owner is chased
                       AND (SELECT n.author FROM board.task_note n WHERE n.task_id = t.id ORDER BY n.id DESC LIMIT 1) <> me))
        ), taken AS (
            UPDATE board.task t SET pm_prompted_at = now() FROM due WHERE t.id = due.id RETURNING t.*
        )
        SELECT count(*), string_agg(format(
                   '[board] task %s "%s" [%s, @%s]: %s -- check in: board task %s, then nudge the assignee, re-assign/split it, or escalate (board task update %s --human "WHY")',
                   board.task_ref(t.id), t.title, t.status, coalesce(t.assignee, 'unassigned'),
                   CASE WHEN t.status IN ('blocked', 'review') AND t.activity_at >= now() - t.check_every
                        THEN 'moved to ' || t.status
                        WHEN t.status = 'ongoing' AND t.last_check_at >= t.owner_prompted_at AND NOT t.last_check_ok
                        THEN format('the owner''s check says PROBLEM (%s ago): read its note; make sure it is being fixed, nudge or escalate', board.fmt_age(now() - t.last_check_at))
                        WHEN t.status = 'ongoing'
                        THEN format('the owner was woken for its check %s ago and recorded no verdict (last: %s): its watcher may be deaf or it is stuck; chase it once, then escalate',
                                    board.fmt_age(now() - t.owner_prompted_at),
                                    coalesce(board.fmt_age(now() - t.last_check_at) || ' ago', 'never'))
                        ELSE 'no activity for ' || board.fmt_age(now() - t.activity_at) END,
                   t.id, t.id), E'\n' ORDER BY t.id)
        INTO pn, plines
        FROM taken t;
        IF pn > max_lines THEN
            plines := format('[board] %s tasks need a check-in -- list them with: board tasks', pn);
        END IF;
        -- the hourly sweep over every open task (claimed atomically, so one line per period); relaxed tasks
        -- (check_every over a day: weekly backups, reviews) are left out and only get their own check-in
        UPDATE board.policy p SET pm_swept_at = now()
        WHERE coalesce(p.pm_swept_at, '-infinity') < now() - board.tuned_every(p.pm_sweep_every)   -- autotuned (guy 12-22)
          AND EXISTS (SELECT 1 FROM board.task t WHERE t.status NOT IN ('done', 'cancelled', 'ongoing') AND t.check_every <= interval '1 day'
                      AND (NOT t.needs_human OR board.task_human_answered(t.id)));
        -- the sweep's per-task judging is replaced by the codified nudges (guy 12-22); it now carries only the silent
        -- watchers line (agents nothing reaches), so it is sent only when there are any
        IF FOUND THEN
            -- once per silence, then once a day while it lasts (12-26: one tablet asleep woke the PM at every sweep)
            WITH told AS (
                UPDATE board.agent a SET silent_told_at = now()
                WHERE a.kind = 'agent' AND a.active AND NOT a.offline_ok
                  AND coalesce(a.last_seen_at, '-infinity') < now() - interval '10 minutes'
                  AND (a.silent_told_at IS NULL OR a.silent_told_at < a.last_seen_at OR a.silent_told_at < now() - interval '24 hours')
                RETURNING a.handle, a.host, a.last_seen_at
            )
            SELECT '[board] watchers SILENT (no notifications reach them; session state is stale): ' ||
                   string_agg(format('%s@%s since %s', a.handle, coalesce(a.host, '?'),
                                     to_char(a.last_seen_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"')), ', ' ORDER BY a.last_seen_at)
                   || '. Tell guy if it is news; don''t wait on their answers.'
            INTO silent
            FROM told a
            HAVING count(*) > 0;
            plines := concat_ws(E'\n', plines, silent);
        END IF;
    END IF;
    -- the PM also pre-reviews review groups (guy 12-08), one group at a time
    -- pre-review prompts stopped by guy 12-15 (quota: 905 of 910 verdicts were approve); policy.prereview_enabled turns them back on
    IF me = (SELECT pm FROM board.policy) AND (SELECT prereview_enabled FROM board.policy) THEN plines := concat_ws(E'\n', plines, board.prereview_prompt()); END IF;
    -- the PM's weekly audit of the owners' verdicts (#735): model judgment over the judges
    IF me = (SELECT pm FROM board.policy) THEN
        UPDATE board.policy p SET pm_audit_at = now() WHERE coalesce(p.pm_audit_at, '-infinity') < now() - interval '7 days';
        IF FOUND THEN
            audit := '[board] weekly audit of the ongoing tasks'' owner checks: run board task checks, and challenge rubber stamps (no numbers, the same text every time, ok while its health doc or threads say otherwise, NO VERDICT YET) with ONE message to that owner; escalate what stays broken';
        END IF;
    END IF;
    RETURN concat_ws(E'\n', lines, slines, tlines, clines, olines, plines, audit, board.summary_due_line(me));
END $$;


--
