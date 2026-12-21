-- Name: summary_span(text, integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_span(slug text, version integer) RETURNS TABLE(id bigint, ts timestamp with time zone, kind text, body text)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
#variable_conflict use_column
DECLARE t0 timestamptz; t1 timestamptz;
BEGIN
    PERFORM board.require_admin();
    WITH v AS (
        SELECT x.version, x.saved_at AS at FROM doc_version x JOIN doc d ON d.id = x.doc_id WHERE d.slug = summary_span.slug
        UNION ALL SELECT d.version, d.updated_at FROM doc d WHERE d.slug = summary_span.slug
    )
    SELECT (SELECT max(v2.at) FROM v v2 WHERE v2.version < summary_span.version), v.at INTO t0, t1
    FROM v WHERE v.version = summary_span.version;
    IF t1 IS NULL THEN RAISE EXCEPTION 'doc "%" has no version %', summary_span.slug, summary_span.version; END IF;
    t0 := coalesce(t0, t1 - interval '1 day');
    RETURN QUERY
    SELECT m.id, m.ts,
           CASE WHEN m.direction = 'out' THEN 'reply' WHEN m.author = 'guy' THEN 'guy'
                WHEN m.body LIKE '[board]%' THEN 'watcher'
                WHEN m.body LIKE 'This session is being continued%' THEN 'compaction' ELSE 'other' END,
           m.body
    FROM claude_msg m WHERE m.ts > t0 AND m.ts <= t1 AND m.direction IN ('in', 'out') ORDER BY m.id;
END $$;


--
