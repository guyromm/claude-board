-- Name: login_problem(board.login_check); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.login_problem(l board.login_check) RETURNS text
    LANGUAGE sql STABLE
    AS $$
    SELECT CASE WHEN NOT l.ok THEN 'FAILING since ' || to_char(l.failing_since AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"')
                WHEN l.checked_at < now() - 2 * l.every THEN 'no check since ' || to_char(l.checked_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"')
                WHEN l.expires_at < now() + interval '5 days' THEN 'expires ' || to_char(l.expires_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"') END
$$;


--
