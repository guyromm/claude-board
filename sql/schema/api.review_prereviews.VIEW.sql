-- Name: review_prereviews; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.review_prereviews AS
 SELECT (e.k)::bigint AS review_id,
    p.grp,
    (e.v ->> 'verdict'::text) AS verdict,
    (e.v ->> 'note'::text) AS note,
    p.summary,
    p.saved_at,
    p.saved_by,
    (g.mark > p.through) AS stale
   FROM ((board.review_prereview p
     CROSS JOIN LATERAL jsonb_each(p.items) e(k, v))
     LEFT JOIN board.review_groups g ON ((g.grp = p.grp)))
  WHERE (p.saved_at IS NOT NULL);


--
