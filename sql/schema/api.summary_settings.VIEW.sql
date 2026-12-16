-- Name: summary_settings; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.summary_settings AS
 SELECT handle,
    summary_days
   FROM board.agent a
  WHERE active;


--
