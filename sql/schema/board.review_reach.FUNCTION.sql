-- Name: review_reach(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_reach() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE n integer;
BEGIN
    WITH o AS (SELECT r.id, r.agent, r.remote, regexp_replace(coalesce(board.remote_repo(r.remote), r.repo), '^.*/', '') AS name FROM review r JOIN review_fact f ON f.review_id = r.id
                WHERE r.status IN ('open', 'changes', 'approved') AND f.superseded_by = '{}'
                  AND f.facts && ARRAY['schema', 'migration', 'api', 'frontend', 'worker', 'extension', 'agent-client', 'code'] AND r.description !~* 'scope:\W*this system only'),
    emb AS (SELECT o.id, array_agg(e.agent ORDER BY e.agent) AS who FROM o JOIN repo_embed e ON e.name = o.name AND e.agent <> o.agent GROUP BY o.id),
    fam AS (SELECT DISTINCT remote, agent FROM review WHERE remote NOT LIKE 'p2p:%' AND created_at > now() - interval '14 days'),
    rec AS (SELECT r.id, r.agent, r.remote, left(r.base, 7) AS b, left(r.merged_sha, 7) AS m, (SELECT left(v.head_sha, 7) FROM review_rev v WHERE v.review_id = r.id ORDER BY v.rev DESC LIMIT 1) AS h
              FROM review r WHERE r.created_at > now() - interval '30 days' AND r.remote IN (SELECT remote FROM fam GROUP BY remote HAVING count(*) > 1)),
    line AS (SELECT a.remote, a.agent, b.agent AS other FROM rec a JOIN rec b ON b.remote = a.remote AND b.agent <> a.agent AND a.b IN (b.m, b.h) AND a.b ~ '^[0-9a-f]{7}$'
              GROUP BY 1, 2, 3 HAVING count(DISTINCT a.id) >= 0.15 * (SELECT count(*) FROM rec c WHERE c.remote = a.remote AND c.agent = a.agent)),
    peers AS (SELECT o.id, o.agent, array_agg(f.agent ORDER BY f.agent) AS who FROM o JOIN fam f ON f.remote = o.remote AND f.agent <> o.agent
               WHERE NOT EXISTS (SELECT 1 FROM line l WHERE l.remote = o.remote AND (l.agent, l.other) IN ((o.agent, f.agent), (f.agent, o.agent))) GROUP BY o.id, o.agent),
    plus AS MATERIALIZED (SELECT p.id, p.agent, l.h FROM peers p JOIN review_line l ON l.review_id = p.id AND l.sign = '+'),
    seen AS MATERIALIZED (SELECT DISTINCT l.h, x.agent FROM review_line l JOIN review x ON x.id = l.review_id WHERE l.sign = '+' AND l.h IN (SELECT h FROM plus)),
    hit AS (SELECT p.id, count(DISTINCT p.h) AS n, count(DISTINCT p.h) FILTER (WHERE s.h IS NOT NULL) AS k
              FROM plus p LEFT JOIN seen s ON s.h = p.h AND s.agent <> p.agent GROUP BY p.id),
    res AS (SELECT o.id, coalesce(emb.who, CASE WHEN hit.n >= 10 AND 2 * hit.k < hit.n THEN peers.who END, '{}') AS who
              FROM o LEFT JOIN emb USING (id) LEFT JOIN peers USING (id) LEFT JOIN hit USING (id))
    UPDATE review_fact f SET missing_at = coalesce(res.who, '{}')
      FROM review r LEFT JOIN res ON res.id = r.id
     WHERE f.review_id = r.id AND f.missing_at IS DISTINCT FROM coalesce(res.who, '{}');
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $_$;


--
