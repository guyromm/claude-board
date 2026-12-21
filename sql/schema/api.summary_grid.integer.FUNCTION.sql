-- Name: summary_grid(integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_grid(days integer DEFAULT 14) RETURNS TABLE(handle text, day date, calls bigint, tokens bigint, version integer, saves integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
#variable_conflict use_column
DECLARE d0 date := (now() AT TIME ZONE 'UTC')::date - (least(greatest(coalesce(summary_grid.days, 14), 1), 90) - 1);
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    WITH sv AS (
        SELECT substr(d.slug, 14) AS h, x.version, x.saved_at AS at FROM doc d JOIN doc_version x ON x.doc_id = d.id
        WHERE d.slug LIKE 'chat-summary-%' AND d.slug !~ '^chat-summary-\d{4}-\d{2}-\d{2}'
        UNION ALL
        SELECT substr(d.slug, 14), d.version, d.updated_at FROM doc d
        WHERE d.slug LIKE 'chat-summary-%' AND d.slug !~ '^chat-summary-\d{4}-\d{2}-\d{2}'
    ), s AS (
        SELECT h, (at AT TIME ZONE 'UTC')::date AS dy, max(version) AS v, count(*)::int AS n FROM sv
        WHERE at >= d0 GROUP BY 1, 2
    ), a AS (
        SELECT m.handle AS h, (m.minute AT TIME ZONE 'UTC')::date AS dy, sum(m.calls)::bigint AS c, sum(m.tok_in + m.tok_out)::bigint AS t
        FROM activity_minute m WHERE m.minute >= d0 GROUP BY 1, 2
    )
    SELECT coalesce(a.h, s.h), coalesce(a.dy, s.dy), coalesce(a.c, 0), coalesce(a.t, 0), s.v, coalesce(s.n, 0)
    FROM a FULL JOIN s ON s.h = a.h AND s.dy = a.dy
    ORDER BY 1, 2;
END $$;


--
