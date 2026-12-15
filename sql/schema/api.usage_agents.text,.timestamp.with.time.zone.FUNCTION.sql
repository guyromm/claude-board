-- Name: usage_agents(text, timestamp with time zone); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.usage_agents(account text, since timestamp with time zone) RETURNS TABLE(handle text, day date, tok_in bigint, tok_out bigint, calls bigint)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    WITH acct AS (SELECT DISTINCT ON (u.handle) u.handle, u.account_uuid FROM board.claude_usage u ORDER BY u.handle, u.at DESC)
    SELECT a.handle, (a.minute AT TIME ZONE 'UTC')::date, sum(a.tok_in)::bigint, sum(a.tok_out)::bigint, sum(a.calls)::bigint
    FROM board.activity_minute a JOIN acct ON acct.handle = a.handle AND acct.account_uuid = account
    WHERE board.require_me() IS NOT NULL AND a.minute >= since AND a.calls > 0
    GROUP BY 1, 2
$$;


--
