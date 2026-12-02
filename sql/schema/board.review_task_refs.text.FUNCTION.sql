-- Name: review_task_refs(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_task_refs(txt text) RETURNS bigint[]
    LANGUAGE sql STABLE
    AS $$
    -- '#431', '#431/', '#162/6': a top-level task id has at most 3 digits, so message ids (#5593) don't match
    SELECT coalesce(array_agg(x.id ORDER BY x.ord), '{}') FROM (
        SELECT DISTINCT ON (t.id) t.id, m.ord
        FROM regexp_matches(coalesce(txt, ''), '#(\d{1,3}(?:/\d+)*)(?![\d])', 'g') WITH ORDINALITY m(g, ord)
        JOIN board.task t ON t.id = board.task_resolve(m.g[1])
        ORDER BY t.id, m.ord) x
$$;


--
