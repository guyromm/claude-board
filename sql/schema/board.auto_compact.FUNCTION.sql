-- Name: auto_compact(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.auto_compact() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE k integer; r record; out text := ''; tune text;
BEGIN
    tune := board.autotune();                       -- hourly; the worker runs this every 10 min (guy 12-22)
    k := board.tuned_compact_k();
    IF coalesce(k, 0) <= 0 THEN RETURN 'off'; END IF;
    FOR r IN
        SELECT a.handle, x.ctx FROM board.agent a
        JOIN LATERAL (SELECT m.ctx FROM board.activity_minute m WHERE m.handle = a.handle AND m.ctx IS NOT NULL
                      AND m.minute > now() - interval '30 minutes' ORDER BY m.minute DESC LIMIT 1) x ON true
        WHERE a.kind = 'agent' AND a.active AND coalesce(a.watcher_version, 0) >= 54 AND x.ctx > k * 1000
          AND NOT EXISTS (SELECT 1 FROM board.input_request q WHERE q.handle = a.handle AND q.kind = 'compact'
                          AND (q.state = 'queued' OR (q.created_at > now() - interval '1 hour' AND q.state <> 'failed')))  -- a busy session ('a turn is still running') is retried every 10 min
    LOOP
        INSERT INTO board.input_request (handle, requested_by, kind) VALUES (r.handle, 'board', 'compact');
        out := out || format('%s %sk; ', r.handle, r.ctx / 1000);
    END LOOP;
    RETURN format('[tune: %s; compact at %sk] ', tune, k) || coalesce(nullif(out, ''), 'none');
END $$;


--
