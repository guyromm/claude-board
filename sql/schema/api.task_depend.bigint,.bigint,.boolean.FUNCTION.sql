-- Name: task_depend(bigint, bigint, boolean); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.task_depend(id bigint, "on" bigint, remove boolean DEFAULT false) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); t board.task; d board.task; loopy boolean;
BEGIN
    SELECT * INTO t FROM board.task x WHERE x.id = task_depend.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'task #% not found', task_depend.id; END IF;
    SELECT * INTO d FROM board.task x WHERE x.id = task_depend."on";
    IF NOT FOUND THEN RAISE EXCEPTION 'task #% not found', task_depend."on"; END IF;
    IF remove THEN
        DELETE FROM board.task_dep x WHERE x.task_id = t.id AND x.depends_on = d.id;
        INSERT INTO board.task_note (task_id, author, body, change) VALUES (t.id, me, '', format('no longer depends on %s', board.task_ref(d.id)));
        IF t.status = 'blocked' AND cardinality(board.task_open_deps(t.id)) = 0 AND EXISTS (SELECT 1 FROM board.task_dep x WHERE x.task_id = t.id) IS NOT TRUE THEN
            RETURN format('%s no longer depends on %s; it stays blocked until you set its status (it may wait on something else)', board.task_ref(t.id), board.task_ref(d.id));
        END IF;
        RETURN format('%s no longer depends on %s', board.task_ref(t.id), board.task_ref(d.id));
    END IF;
    WITH RECURSIVE dn AS (SELECT x.depends_on FROM board.task_dep x WHERE x.task_id = d.id
                          UNION SELECT x.depends_on FROM board.task_dep x JOIN dn ON x.task_id = dn.depends_on)
    SELECT EXISTS (SELECT 1 FROM dn WHERE dn.depends_on = t.id) INTO loopy;
    IF loopy OR d.id = t.id THEN RAISE EXCEPTION 'that would be a loop: % already depends on %', board.task_ref(d.id), board.task_ref(t.id); END IF;
    INSERT INTO board.task_dep (task_id, depends_on, created_by) VALUES (t.id, d.id, me) ON CONFLICT DO NOTHING;
    IF d.status IN ('done', 'cancelled') THEN
        INSERT INTO board.task_note (task_id, author, body, change) VALUES (t.id, me, '', format('depends on %s (already %s)', board.task_ref(d.id), d.status));
        RETURN format('%s depends on %s, which is already %s: nothing blocks it', board.task_ref(t.id), board.task_ref(d.id), d.status);
    END IF;
    UPDATE board.task x SET status = CASE WHEN x.status IN ('todo', 'doing') THEN 'blocked' ELSE x.status END,
           status_changed_at = CASE WHEN x.status IN ('todo', 'doing') THEN now() ELSE x.status_changed_at END,
           updated_at = now(), activity_at = now()
    WHERE x.id = t.id;
    INSERT INTO board.task_note (task_id, author, body, change)
    VALUES (t.id, me, '', concat_ws('; ', format('depends on %s (%s, @%s)', board.task_ref(d.id), d.status, coalesce(d.assignee, 'unassigned')),
                                     CASE WHEN t.status IN ('todo', 'doing') THEN format('status: %s -> blocked', t.status) END));
    RETURN format('%s now depends on %s "%s" [%s, @%s]%s; it goes back to todo by itself when that is done, and nudges skip it meanwhile',
                  board.task_ref(t.id), board.task_ref(d.id), d.title, d.status, coalesce(d.assignee, 'unassigned'),
                  CASE WHEN t.status IN ('todo', 'doing') THEN ' and is blocked' ELSE '' END);
END $$;


--
