-- Name: activity_push(text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.activity_push(data text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_me(); n integer;
BEGIN
    -- v16 read every transcript of the unix user: agents sharing one (caladan) reported each other's work. v17 reads
    -- only its own session's directory, from scratch (a new state file); v16's pushes are dropped.
    IF coalesce((SELECT a.watcher_version FROM board.agent a WHERE a.handle = me), 0) < 17 THEN
        RETURN 'ok 0 minutes (watcher older than v17: ignored)';
    END IF;
    WITH l AS (
        SELECT split_part(x, E'\t', 1) AS e, split_part(x, E'\t', 2) AS c, split_part(x, E'\t', 3) AS r,
               split_part(x, E'\t', 4) AS cx, split_part(x, E'\t', 5) AS ti, split_part(x, E'\t', 6) AS tt,
               split_part(x, E'\t', 7) AS cl, ordinality AS o
        FROM regexp_split_to_table(coalesce(data, ''), E'\n') WITH ORDINALITY x
    ), p AS (
        SELECT date_trunc('minute', to_timestamp(e::bigint)) AS minute,
               CASE WHEN c ~ '^\d{1,6}$' THEN c::integer ELSE 0 END AS c,
               CASE WHEN cx ~ '^\d{1,8}$' THEN cx::integer END AS cx,
               CASE WHEN ti ~ '^\d{1,12}$' THEN ti::bigint ELSE 0 END AS ti,
               CASE WHEN tt ~ '^\d{1,12}$' THEN tt::bigint ELSE 0 END AS tt,
               CASE WHEN cl ~ '^\d{1,6}$' THEN cl::integer ELSE 0 END AS cl, o,
               ARRAY(SELECT DISTINCT left(t, 40) FROM regexp_split_to_table(r, ' ') t
                     WHERE t ~ '^([tpmn]:\d[\d/]*|u:[A-Za-z0-9_.-]{1,30})$' LIMIT 40) AS refs
        FROM l WHERE e ~ '^\d{9,11}$'
    ), f AS (
        SELECT p.minute, r FROM p, unnest(p.refs) r
    ), g AS (
        SELECT p.minute, sum(p.c)::integer AS c,
               coalesce((SELECT array_agg(DISTINCT f.r) FROM f WHERE f.minute = p.minute), '{}') AS refs,
               (array_agg(p.cx ORDER BY p.o DESC) FILTER (WHERE p.cx IS NOT NULL))[1] AS cx,   -- the main session's file
               sum(p.ti)::bigint AS ti, sum(p.tt)::bigint AS tt, sum(p.cl)::integer AS cl
        FROM p GROUP BY p.minute
    ), ins AS (
        INSERT INTO board.activity_minute AS a (handle, minute, lines, refs, targets, ctx, tok_in, tok_out, calls)
        SELECT me, g.minute, g.c, g.refs,
               ARRAY(SELECT DISTINCT x FROM unnest(g.refs) r, board.activity_target(r, g.minute) x WHERE x IS NOT NULL),
               g.cx, g.ti, g.tt, g.cl
        FROM g WHERE g.minute > now() - interval '400 days' AND g.minute < now() + interval '10 minutes'
        ON CONFLICT (handle, minute) DO UPDATE SET
            lines = a.lines + EXCLUDED.lines,
            ctx = coalesce(EXCLUDED.ctx, a.ctx),
            tok_in = a.tok_in + EXCLUDED.tok_in, tok_out = a.tok_out + EXCLUDED.tok_out, calls = a.calls + EXCLUDED.calls,
            refs = ARRAY(SELECT DISTINCT u FROM unnest(a.refs || EXCLUDED.refs) u),
            targets = ARRAY(SELECT DISTINCT u FROM unnest(a.targets || EXCLUDED.targets) u),
            pushed_at = now()
        RETURNING 1
    )
    SELECT count(*) INTO n FROM ins;
    RETURN format('ok %s minutes', n);
END $_$;


--
