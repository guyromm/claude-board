-- Name: activity_context(timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.activity_context(since timestamp with time zone, until timestamp with time zone DEFAULT now()) RETURNS TABLE(handle text, ctx_now integer, ctx_at timestamp with time zone, ctx_peak integer, ctx_avg integer, tok_in bigint, tok_out bigint, calls bigint)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT g.handle, l.ctx, l.minute, g.peak, g.avg, g.ti, g.tt, g.cl
    FROM (SELECT a.handle, max(a.ctx) AS peak, round(avg(a.ctx))::integer AS avg,
                 sum(a.tok_in)::bigint AS ti, sum(a.tok_out)::bigint AS tt, sum(a.calls)::bigint AS cl
          FROM board.activity_minute a
          WHERE a.minute >= since AND a.minute < until AND a.calls > 0
          GROUP BY a.handle) g
    LEFT JOIN LATERAL (SELECT a.ctx, a.minute FROM board.activity_minute a
                       WHERE a.handle = g.handle AND a.ctx IS NOT NULL AND a.minute < until
                       ORDER BY a.minute DESC LIMIT 1) l ON true
    WHERE board.require_me() IS NOT NULL
$$;


--
