-- Name: task_check(bigint, boolean, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.task_check(id bigint, ok boolean, note text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); t board.task; body text := btrim(coalesce(task_check.note, ''));
BEGIN
    SELECT * INTO t FROM task x WHERE x.id = task_check.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no task %', task_check.id; END IF;
    IF t.status <> 'ongoing' THEN RAISE EXCEPTION 'task #% is %, not ongoing: checks are for ongoing tasks', t.path, t.status; END IF;
    IF me IS DISTINCT FROM t.assignee AND me <> (SELECT pm FROM policy) AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'task #% is %''s to check', t.path, coalesce(t.assignee, 'unassigned') USING ERRCODE = '42501';
    END IF;
    IF length(body) < 30 THEN
        RAISE EXCEPTION 'say what you checked and the numbers (-m "..."): a verdict without evidence is not a check'
            USING HINT = 'e.g. -m "24 h: N collected, N passed, N on site; compared with the plan in the description: ..."';
    END IF;
    UPDATE task x SET last_check_at = now(), last_check_ok = task_check.ok, last_check_by = me, activity_at = now(), updated_at = now()
    WHERE x.id = t.id;
    INSERT INTO task_note (task_id, author, body, change) VALUES (t.id, me, body, CASE WHEN task_check.ok THEN 'check: ok' ELSE 'check: PROBLEM' END);
    RETURN format('task #%s check recorded: %s (next due in %s)', t.path, CASE WHEN task_check.ok THEN 'ok' ELSE 'PROBLEM (the PM is told)' END,
                  board.fmt_age(t.check_every));
END $$;


--
