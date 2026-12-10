-- Name: task_checks(integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.task_checks(days integer DEFAULT 7) RETURNS api."text/plain"
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce(string_agg(format('#%s @%s every %s: %s%s', t.path, coalesce(t.assignee, '-'), board.fmt_age(t.check_every),
               CASE WHEN t.last_check_at IS NULL THEN 'NO VERDICT YET'
                    ELSE format('last %s %s ago', CASE WHEN t.last_check_ok THEN 'ok' ELSE 'PROBLEM' END, board.fmt_age(now() - t.last_check_at)) END,
               coalesce((SELECT string_agg(format(E'\n    %s %s: %s', to_char(n.created_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'),
                                                  substr(n.change, 8), left(regexp_replace(n.body, '\s+', ' ', 'g'), 300)), '' ORDER BY n.id DESC)
                         FROM task_note n WHERE n.task_id = t.id AND n.change LIKE 'check: %'
                           AND n.created_at > now() - make_interval(days => task_checks.days)), '')),
               E'\n' ORDER BY t.path), 'no ongoing tasks')
    FROM task t WHERE t.status = 'ongoing';
$$;


--
