-- Name: summary_cover(text, date, date, timestamp with time zone); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_cover(handle text, day_from date, day_to date, saved_at timestamp with time zone) RETURNS TABLE(msgs integer, covered integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
#variable_conflict use_column
DECLARE h text := summary_cover.handle; sv timestamptz := summary_cover.saved_at;
        a timestamptz := summary_cover.day_from::timestamp AT TIME ZONE 'UTC';
        b timestamptz := (summary_cover.day_to + 1)::timestamp AT TIME ZONE 'UTC';
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    WITH mm AS (
        SELECT x.ts AS ts FROM claude_msg x WHERE h = 'board' AND x.direction IN ('in', 'out') AND x.ts >= a AND x.ts < b
        UNION ALL SELECT m.created_at FROM message m WHERE m.sender = h AND m.created_at >= a AND m.created_at < b
        UNION ALL SELECT m.created_at FROM message m JOIN recipient r ON r.message_id = m.id
                  WHERE r.handle = h AND m.created_at >= a AND m.created_at < b
    )
    SELECT count(*)::int, count(*) FILTER (WHERE mm.ts <= sv)::int FROM mm;
END $$;


--
