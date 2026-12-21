-- Name: summary_span(text, integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_span(slug text, version integer) RETURNS TABLE(id bigint, ts timestamp with time zone, kind text, body text)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
#variable_conflict use_column
DECLARE t0 timestamptz; t1 timestamptz; h text;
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
    IF summary_span.slug <> 'chat-summary-board' THEN
        -- another agent: its chat is on its own host; the board messages it got and sent in the span are what the board holds
        h := regexp_replace(substr(summary_span.slug, 14), '-\d{4}-\d{2}-\d{2}$', '');
        RETURN QUERY
        SELECT m.id, m.created_at, CASE WHEN m.sender = h THEN 'sent' ELSE 'got' END,
               format('%s → %s: %s', m.sender, (SELECT string_agg(r.handle, ', ') FROM recipient r WHERE r.message_id = m.id), m.subject)
               || E'\n\n' || left(m.body, 2000)
        FROM message m
        WHERE m.created_at > t0 AND m.created_at <= t1
          AND (m.sender = h OR EXISTS (SELECT 1 FROM recipient r WHERE r.message_id = m.id AND r.handle = h))
        ORDER BY m.id;
        RETURN;
    END IF;
    RETURN QUERY
    SELECT m.id, m.ts,
           CASE WHEN m.direction = 'out' THEN 'reply' WHEN m.author = 'guy' THEN 'guy'
                WHEN m.body LIKE '[board]%' THEN 'watcher'
                WHEN m.body LIKE 'This session is being continued%' THEN 'compaction' ELSE 'other' END,
           m.body
    FROM claude_msg m WHERE m.ts > t0 AND m.ts <= t1 AND m.direction IN ('in', 'out') ORDER BY m.id;
END $_$;


--
