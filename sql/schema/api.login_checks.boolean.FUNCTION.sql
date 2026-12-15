-- Name: login_checks(boolean); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.login_checks(mine boolean DEFAULT false) RETURNS api."text/plain"
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce(string_agg(format('%-6s %s/%s  checked %s by %s%s%s', CASE WHEN board.login_problem(l) IS NULL THEN 'ok' ELSE 'PROBLEM' END,
                                      l.owner, l.name, to_char(l.checked_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'), l.checked_by,
                                      coalesce(' · ' || board.login_problem(l), ''), coalesce(' · ' || l.detail, '')),
                               E'\n' ORDER BY board.login_problem(l) IS NULL, l.owner, l.name), 'no logins recorded yet')
    FROM board.login_check l WHERE NOT login_checks.mine OR l.owner = board.me()
$$;


--
