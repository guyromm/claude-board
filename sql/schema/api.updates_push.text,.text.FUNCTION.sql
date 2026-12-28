-- Name: updates_push(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.updates_push(data text, root text DEFAULT ''::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); baseline boolean; sec integer; com integer; libs integer; parts text[] := '{}';
BEGIN
    IF length(data) > 500000 THEN RAISE EXCEPTION 'too much data (max 500000 characters)'; END IF;
    baseline := NOT EXISTS (SELECT 1 FROM code_run r WHERE r.handle = me);
    CREATE TEMP TABLE cu_new ON COMMIT DROP AS
    SELECT DISTINCT ON (f[1], f[2], x.item) f[1] AS kind, left(f[2], 300) AS place, x.item,
           left(x.value, 300) AS value, left(x.detail, 600) AS detail
      FROM regexp_split_to_table(data, E'\r?\n') l CROSS JOIN LATERAL (SELECT string_to_array(l, E'\t') AS f) a
           -- a Python finding is one line per package: "pillow 10.2.0: 3 known holes, ...", keyed by the package
           CROSS JOIN LATERAL (SELECT left(CASE WHEN f[1] = 'audit' AND f[3] = 'python' THEN 'python ' || split_part(coalesce(f[4], ''), ' ', 1)
                                                ELSE coalesce(f[3], '') END, 300) AS item,
                                      coalesce(f[4], '') AS value, coalesce(f[5], '') AS detail) x
     WHERE f[1] IN ('git', 'offer', 'npm', 'pip', 'audit', 'error') AND coalesce(f[2], '') <> ''
     ORDER BY f[1], f[2], x.item;
    -- new = not in last week's list, more commits / holes than then, or as many commits but others
    SELECT count(*) FILTER (WHERE n.kind = 'audit'), count(*) FILTER (WHERE n.kind = 'git') INTO sec, com
      FROM cu_new n LEFT JOIN code_update o ON (o.handle, o.kind, o.place, o.item) = (me, n.kind, n.place, n.item)
      CROSS JOIN LATERAL (SELECT board.lead_count(n.value) AS nn, board.lead_count(o.value) AS oo) c
     WHERE n.kind IN ('audit', 'git')
       AND (o.handle IS NULL OR c.nn > c.oo OR (n.kind = 'git' AND c.nn = c.oo AND n.detail <> o.detail));
    SELECT count(*) INTO libs FROM cu_new n WHERE n.kind IN ('npm', 'pip');
    DELETE FROM code_update o WHERE o.handle = me AND NOT EXISTS
        (SELECT 1 FROM cu_new n WHERE (n.kind, n.place, n.item) = (o.kind, o.place, o.item)
             -- a check that failed this week says nothing about last week's finding there
             OR (n.kind = 'error' AND n.place = o.place AND o.kind <> 'error'));
    INSERT INTO code_update AS o (handle, kind, place, item, value, detail)
    SELECT me, n.kind, n.place, n.item, n.value, n.detail FROM cu_new n
        ON CONFLICT (handle, kind, place, item) DO UPDATE SET value = EXCLUDED.value, detail = EXCLUDED.detail;
    INSERT INTO code_run AS r (handle, root) VALUES (me, left(root, 300))
        ON CONFLICT (handle) DO UPDATE SET ran_at = now(), root = EXCLUDED.root;
    DROP TABLE cu_new;
    IF baseline THEN RETURN ''; END IF;
    IF sec > 0 THEN parts := parts || format('%s with known security holes (fix within 2 days)', sec); END IF;
    IF com > 0 THEN parts := parts || format('%s shared branch(es) with commits you lack', com); END IF;
    IF libs > 0 AND (SELECT r.libs_told_at < now() - interval '30 days' FROM code_run r WHERE r.handle = me) THEN
        parts := parts || format('%s newer library versions (once a month)', libs);
        UPDATE code_run r SET libs_told_at = now() WHERE r.handle = me;
    END IF;
    IF cardinality(parts) = 0 THEN RETURN ''; END IF;
    UPDATE code_run r SET told_at = now() WHERE r.handle = me;
    RETURN format('[board] weekly code check, new since last week: %s -- the list is in ~/.board/updates.txt, what to do in: board doc code-updates (take it, or note why not on a task of yours; no reply needed)',
                  array_to_string(parts, '; '));
END $$;


--
