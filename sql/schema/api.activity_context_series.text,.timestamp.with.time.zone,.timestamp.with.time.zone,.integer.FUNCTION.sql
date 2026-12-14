-- Name: activity_context_series(text, timestamp with time zone, timestamp with time zone, integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.activity_context_series(who text, since timestamp with time zone, until timestamp with time zone DEFAULT now(), step integer DEFAULT 30) RETURNS TABLE(at timestamp with time zone, ctx integer, tok_in bigint, tok_out bigint, calls bigint)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT to_timestamp(floor(extract(epoch FROM a.minute) / (greatest(step, 1) * 60)) * greatest(step, 1) * 60),
           max(a.ctx), sum(a.tok_in)::bigint, sum(a.tok_out)::bigint, sum(a.calls)::bigint
    FROM board.activity_minute a
    WHERE a.handle = who AND a.minute >= since AND a.minute < until AND a.calls > 0 AND board.require_me() IS NOT NULL
    GROUP BY 1
$$;


--
