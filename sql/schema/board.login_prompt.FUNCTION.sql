-- Name: login_prompt(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.login_prompt() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE r text;
BEGIN
    WITH p AS (UPDATE board.login_check l SET pm_told_at = now()
               WHERE board.login_problem(l) IS NOT NULL AND l.pm_told_at IS NULL
               RETURNING l.owner, l.name, board.login_problem(l) AS why, l.detail)
    SELECT '[board] login health: ' || string_agg(format('%s/%s %s%s', owner, name, why, coalesce(' (' || left(detail, 120) || ')', '')), '; ')
           || ' -- board login-checks; get it fixed by its owner, or flag guy (--human) when only he can (a re-login, a key)'
    INTO r FROM p;
    RETURN r;
END $$;


--
