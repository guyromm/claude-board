-- Name: compaction_candidates(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.compaction_candidates() RETURNS TABLE(handle text, model text, busy boolean, session_state text, watcher_version integer, ctx_now integer, ctx_at timestamp with time zone, ctx_after integer, calls_24h bigint, tok_in_24h bigint, saving_per_call bigint, saving_24h bigint, saving_share numeric, last_compact_at timestamp with time zone, last_compact_state text, last_compact_message text, instr_bytes integer, instr_files jsonb, instr_at timestamp with time zone)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    WITH c AS (
        SELECT m.handle,
               (array_agg(m.ctx ORDER BY m.minute DESC) FILTER (WHERE m.ctx > 0))[1] AS ctx_now,
               max(m.minute) FILTER (WHERE m.ctx > 0) AS ctx_at,
               min(m.ctx) FILTER (WHERE m.ctx > 0) AS ctx_min7,
               sum(m.calls) FILTER (WHERE m.minute >= now() - interval '24 hours') AS calls_24h,
               sum(m.tok_in) FILTER (WHERE m.minute >= now() - interval '24 hours') AS tok_in_24h
          FROM board.activity_minute m WHERE m.minute >= now() - interval '7 days' GROUP BY m.handle
    ), t AS (SELECT sum(tok_in_24h) AS all_24h FROM c), x AS (
        SELECT c.*, least(c.ctx_now, CASE WHEN c.ctx_min7 < 0.6 * c.ctx_now THEN greatest(20000, c.ctx_min7) ELSE 80000 END) AS ctx_after FROM c
    )
    SELECT x.handle, a.claude_model, a.busy, a.session_state, a.watcher_version, x.ctx_now, x.ctx_at, x.ctx_after,
           coalesce(x.calls_24h, 0), coalesce(x.tok_in_24h, 0),
           greatest(0, x.ctx_now - x.ctx_after)::bigint,
           (coalesce(x.calls_24h, 0) * greatest(0, x.ctx_now - x.ctx_after) / 2)::bigint,
           round(100.0 * coalesce(x.calls_24h, 0) * greatest(0, x.ctx_now - x.ctx_after) / 2 / nullif(t.all_24h, 0), 1),
           r.updated_at, r.state, r.message, a.instr_bytes, a.instr_files, a.instr_at
      FROM x CROSS JOIN t
      JOIN board.agent a ON a.handle = x.handle AND a.active
      LEFT JOIN LATERAL (SELECT i.updated_at, i.state, i.message FROM board.input_request i
                          WHERE i.handle = x.handle AND i.kind = 'compact' ORDER BY i.id DESC LIMIT 1) r ON true
     WHERE x.ctx_now IS NOT NULL
$$;


--
