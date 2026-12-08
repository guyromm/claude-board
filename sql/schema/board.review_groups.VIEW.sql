-- Name: review_groups; Type: VIEW; Schema: board; Owner: -
--

CREATE OR REPLACE VIEW board.review_groups AS
 WITH g AS (
         SELECT board.review_group(r.*) AS grp,
            r.id,
            r.status,
            board.review_mark(r.*) AS mark
           FROM board.review r
        )
 SELECT g.grp,
    max(g.mark) AS mark,
    array_agg(g.id ORDER BY g.id) FILTER (WHERE (g.status = 'open'::text)) AS open_ids,
    array_agg(g.id ORDER BY g.id) AS all_ids,
    p.through,
    p.saved_at,
    p.prompted_at,
    p.prompted_mark
   FROM (g
     LEFT JOIN board.review_prereview p ON ((p.grp = g.grp)))
  GROUP BY g.grp, p.through, p.saved_at, p.prompted_at, p.prompted_mark
 HAVING bool_or((g.status = 'open'::text));


--
