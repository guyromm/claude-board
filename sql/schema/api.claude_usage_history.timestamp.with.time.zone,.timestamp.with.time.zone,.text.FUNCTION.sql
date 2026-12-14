-- Name: claude_usage_history(timestamp with time zone, timestamp with time zone, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.claude_usage_history(since timestamp with time zone, until timestamp with time zone DEFAULT now(), account text DEFAULT NULL::text) RETURNS TABLE(at timestamp with time zone, account_uuid text, handle text, weekly_pct numeric, weekly_resets timestamp with time zone, session_pct numeric, session_resets timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT u.at, u.account_uuid, u.handle, u.weekly_pct, u.weekly_resets, u.session_pct, u.session_resets
    FROM board.claude_usage u
    WHERE u.at >= since AND u.at < until AND (account IS NULL OR u.account_uuid = account) AND board.require_me() IS NOT NULL
$$;


--
