-- Name: login_check(text, boolean, text, timestamp with time zone, interval, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.login_check(name text, ok boolean, detail text DEFAULT NULL::text, expires timestamp with time zone DEFAULT NULL::timestamp with time zone, every interval DEFAULT NULL::interval, owner text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); o text := coalesce(nullif(btrim(login_check.owner), ''), me); prev board.login_check;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM agent a WHERE a.handle = o) THEN RAISE EXCEPTION 'no agent %', o; END IF;
    IF login_check.every < interval '5 minutes' THEN
        RAISE EXCEPTION '--every must be at least 5 minutes; to stop checking a login, remove it: board login-check NAME --remove';
    END IF;
    SELECT * INTO prev FROM board.login_check l WHERE l.owner = o AND l.name = login_check.name;
    INSERT INTO board.login_check AS l (owner, name, ok, detail, expires_at, every, checked_at, checked_by, failing_since, pm_told_at)
    VALUES (o, login_check.name, login_check.ok, nullif(btrim(login_check.detail), ''), login_check.expires,
            coalesce(login_check.every, '1 day'), now(), me, CASE WHEN login_check.ok THEN NULL ELSE now() END, NULL)
    ON CONFLICT ON CONSTRAINT login_check_pkey DO UPDATE SET
        ok = EXCLUDED.ok, detail = EXCLUDED.detail, checked_at = now(), checked_by = me,
        expires_at = coalesce(EXCLUDED.expires_at, l.expires_at),
        every = coalesce(login_check.every, l.every),
        failing_since = CASE WHEN EXCLUDED.ok THEN NULL ELSE coalesce(l.failing_since, now()) END,
        -- a changed state (ok <-> fail, or a new expiry) is a new problem, told again; a repeat of the same one is not
        pm_told_at = CASE WHEN EXCLUDED.ok IS DISTINCT FROM l.ok
                            OR coalesce(EXCLUDED.expires_at, l.expires_at) IS DISTINCT FROM l.expires_at THEN NULL
                          ELSE l.pm_told_at END;
    RETURN format('login %s/%s: %s%s', o, login_check.name, CASE WHEN login_check.ok THEN 'ok' ELSE 'FAILING (board is told once)' END,
                  CASE WHEN login_check.expires IS NOT NULL THEN ', expires ' || to_char(login_check.expires AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI"Z"') ELSE '' END)
           -- retired at the cut-over (12-17 10:00Z, #65/30/1): say so, or callers keep feeding a register nobody watches
           || CASE WHEN NOT (SELECT login_alerts_enabled FROM board.policy)
                   THEN E'\nNOTE: board login-check is RETIRED (12-17): this went to the board, which no longer alerts. Report with /usr/local/bin/login-check (same arguments) to resource-manager''s register: https://board.webgma.co.il/docs/login-health'
                   ELSE '' END;
END $$;


--
