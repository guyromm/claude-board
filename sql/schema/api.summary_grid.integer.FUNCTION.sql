-- Name: summary_grid(integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_grid(days integer DEFAULT 14) RETURNS TABLE(handle text, day date, calls bigint, tokens bigint, version integer, saves integer, day_version integer, msgs integer, covered integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
#variable_conflict use_column
DECLARE d0 date := (now() AT TIME ZONE 'UTC')::date - (least(greatest(coalesce(summary_grid.days, 14), 1), 90) - 1);
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    -- a live doc stands for a day only when its window is one day (board); the others' live docs cover their last 7
    -- days (guy 12-21: slownews's 17..21 Dec summary sat in the 21st's cell), so their days show only day docs
    WITH live AS (
        SELECT d.* FROM doc d JOIN agent ag ON ag.handle = substr(d.slug, 14) AND ag.summary_days = 1
        WHERE d.slug LIKE 'chat-summary-%'
    ), sv AS (
        SELECT substr(d.slug, 14) AS h, x.version, x.saved_at AS at FROM live d JOIN doc_version x ON x.doc_id = d.id
        UNION ALL
        SELECT substr(d.slug, 14), d.version, d.updated_at FROM live d
    ), s AS (
        SELECT h, (at AT TIME ZONE 'UTC')::date AS dy, max(version) AS v, count(*)::int AS n, max(at) AS at FROM sv
        WHERE at >= d0 GROUP BY 1, 2
    ), dd AS (
        SELECT m[1] AS h, m[2]::date AS dy, d.version AS v, d.updated_at AS at
        FROM doc d, regexp_match(d.slug, '^chat-summary-(.+)-(\d{4}-\d{2}-\d{2})$') m
        WHERE d.slug ~ '^chat-summary-.+-\d{4}-\d{2}-\d{2}$' AND m[2]::date >= d0
    ), a AS (
        SELECT m.handle AS h, (m.minute AT TIME ZONE 'UTC')::date AS dy, sum(m.calls)::bigint AS c, sum(m.tok_in + m.tok_out)::bigint AS t
        FROM activity_minute m WHERE m.minute >= d0 GROUP BY 1, 2
    ), mm AS (
        -- how due a refresh is (guy 12-22): the messages of each agent and day (board: its chat with guy, both directions;
        -- the others: the board messages they got and sent), against the time the cell's newest summary was saved
        SELECT 'board'::text AS h, x.ts AS ts FROM claude_msg x WHERE x.direction IN ('in', 'out') AND x.ts >= d0
        UNION ALL SELECT m.sender, m.created_at FROM message m WHERE m.created_at >= d0
        UNION ALL SELECT r.handle, m.created_at FROM message m JOIN recipient r ON r.message_id = m.id WHERE m.created_at >= d0
    ), k AS (
        SELECT h, dy FROM a UNION SELECT h, dy FROM s UNION SELECT h, dy FROM dd
    )
    SELECT k.h, k.dy, coalesce(a.c, 0), coalesce(a.t, 0), s.v, coalesce(s.n, 0), dd.v, cnt.n, cnt.c
    FROM k LEFT JOIN a ON a.h = k.h AND a.dy = k.dy LEFT JOIN s ON s.h = k.h AND s.dy = k.dy
           LEFT JOIN dd ON dd.h = k.h AND dd.dy = k.dy
           LEFT JOIN LATERAL (
               SELECT count(*)::int AS n, count(*) FILTER (WHERE mm.ts <= greatest(dd.at, s.at))::int AS c FROM mm
               WHERE mm.h = k.h AND mm.ts >= k.dy::timestamp AT TIME ZONE 'UTC' AND mm.ts < (k.dy + 1)::timestamp AT TIME ZONE 'UTC'
           ) cnt ON true
    ORDER BY 1, 2;
END $_$;


--
