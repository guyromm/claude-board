-- Name: summary_settings; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.summary_settings AS
 SELECT a.handle,
    a.summary_days,
    (a.summary_every)::text AS summary_every,
    d.updated_at AS live_saved_at,
    a.summary_pct
   FROM (board.agent a
     LEFT JOIN board.doc d ON ((d.slug = ('chat-summary-'::text || a.handle))))
  WHERE (a.active AND (a.kind = 'agent'::text));


--
