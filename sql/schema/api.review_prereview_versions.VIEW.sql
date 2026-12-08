-- Name: review_prereview_versions; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.review_prereview_versions AS
 SELECT (e.k)::bigint AS review_id,
    v.grp,
    v.version,
    (e.v ->> 'verdict'::text) AS verdict,
    (e.v ->> 'note'::text) AS note,
    v.summary,
    v.saved_at,
    v.saved_by
   FROM (board.review_prereview_version v
     CROSS JOIN LATERAL jsonb_each(v.items) e(k, v));


--
