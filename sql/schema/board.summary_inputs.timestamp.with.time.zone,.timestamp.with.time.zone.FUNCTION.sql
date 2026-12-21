-- Name: summary_inputs(timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_inputs(t0 timestamp with time zone, t1 timestamp with time zone) RETURNS jsonb
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE r jsonb;
BEGIN
    WITH m AS (
        SELECT id, ts, direction, body, length(body) AS len,
               CASE WHEN direction = 'out' THEN 'reply'
                    WHEN direction <> 'in' THEN 'sys'
                    WHEN author = 'guy' THEN 'guy'
                    WHEN body LIKE '[board]%' THEN 'watcher'
                    WHEN body LIKE 'This session is being continued%' THEN 'compaction'
                    ELSE 'other' END AS kind
        FROM claude_msg WHERE ts > coalesce(t0, t1 - interval '1 day') AND ts <= t1
    ), p AS (
        SELECT id, ts, kind, body FROM m WHERE kind IN ('guy', 'watcher') ORDER BY id DESC LIMIT 1
    ), c AS (
        SELECT id, ts FROM claude_msg WHERE ts <= t1 AND direction = 'in' AND body LIKE 'This session is being continued%'
        ORDER BY id DESC LIMIT 1
    )
    SELECT jsonb_build_object(
        'from', coalesce(t0, t1 - interval '1 day'), 'to', t1,
        'first_id', (SELECT min(id) FROM m), 'last_id', (SELECT max(id) FROM m),
        'counts', coalesce((SELECT jsonb_object_agg(kind, jsonb_build_object('n', n, 'chars', ch))
                            FROM (SELECT kind, count(*) n, sum(len) ch FROM m WHERE kind <> 'sys' GROUP BY kind) k), '{}'),
        'compactions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'ts', ts) ORDER BY id) FROM m WHERE kind = 'compaction'), '[]'),
        'context_from', (SELECT jsonb_build_object('id', id, 'ts', ts) FROM c),
        'prompt', (SELECT jsonb_build_object('id', id, 'ts', ts, 'kind', kind, 'body', left(body, 8000)) FROM p),
        'guy', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'ts', ts, 'body', left(body, 2000)) ORDER BY id)
                         FROM m WHERE kind = 'guy'), '[]'))
    INTO r;
    RETURN r;
END $$;


--
