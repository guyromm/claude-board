-- Name: activity_tokens(timestamp with time zone, timestamp with time zone, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.activity_tokens(since timestamp with time zone, until timestamp with time zone DEFAULT now(), bucket text DEFAULT 'day'::text, tz text DEFAULT 'UTC'::text) RETURNS TABLE(handle text, day date, target text, tok_in numeric, tok_out numeric, calls numeric)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT p.handle, CASE WHEN bucket = 'total' THEN NULL ELSE (p.minute AT TIME ZONE tz)::date END, p.target,
           round(sum(a.tok_in * p.weight)), round(sum(a.tok_out * p.weight)), round(sum(a.calls * p.weight), 1)
    FROM board.activity_painted(since, until) p
    JOIN board.activity_minute a ON a.handle = p.handle AND a.minute = p.minute
    WHERE board.require_me() IS NOT NULL AND a.calls > 0
    GROUP BY 1, 2, 3
$$;


--
