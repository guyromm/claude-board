-- Name: task_cadence(bigint, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.task_cadence(id bigint, cadence text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); c text := nullif(lower(btrim(task_cadence.cadence)), ''); t board.task;
BEGIN
    IF c IS NOT NULL AND c NOT IN ('continuous', 'hourly', 'daily', 'weekly', 'monthly') THEN
        RAISE EXCEPTION 'cadence must be continuous, hourly, daily, weekly or monthly';
    END IF;
    UPDATE task x SET cadence = c, updated_at = now() WHERE x.id = task_cadence.id RETURNING * INTO t;
    IF NOT FOUND THEN RAISE EXCEPTION 'no task %', task_cadence.id; END IF;
    INSERT INTO task_note (task_id, author, body, change) VALUES (t.id, me, '', 'cadence: ' || coalesce(c, '-'));
    RETURN format('task #%s cadence: %s', t.path, coalesce(c, '(none)'));
END $$;


--
