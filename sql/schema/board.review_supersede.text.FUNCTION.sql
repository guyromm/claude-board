-- Name: review_supersede(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_supersede(only_repo text DEFAULT NULL::text) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE n integer;
BEGIN
    WITH a AS (SELECT r.id, r.repo FROM board.review r WHERE r.status = 'open' AND (only_repo IS NULL OR r.repo = only_repo)),
    plus AS (SELECT a.id, a.repo, l.h FROM a JOIN board.review_line l ON l.review_id = a.id AND l.sign = '+'),
    tot AS (SELECT id, count(*) AS n FROM plus GROUP BY id),
    hit AS (SELECT p.id, p.h, b.id AS by_id
              FROM plus p JOIN board.review_line m ON m.h = p.h AND m.sign = '-' AND m.review_id > p.id
              JOIN board.review b ON b.id = m.review_id AND b.repo = p.repo AND b.merged_sha IS NOT NULL),
    agg AS (SELECT t.id, t.n, count(DISTINCT h.h) AS k, array_agg(DISTINCT h.by_id ORDER BY h.by_id) FILTER (WHERE h.by_id IS NOT NULL) AS bys
              FROM tot t LEFT JOIN hit h ON h.id = t.id GROUP BY t.id, t.n)
    UPDATE board.review_fact f SET superseded_share = round(agg.k::numeric / agg.n, 2),
           superseded_by = CASE WHEN agg.n >= 3 AND agg.k >= 0.9 * agg.n THEN coalesce(agg.bys, '{}') ELSE '{}' END
      FROM agg WHERE f.review_id = agg.id;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;


--
