-- Name: api_specs; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.api_specs AS
 SELECT slug AS system,
    name,
    owner,
    api_spec_url
   FROM board.system s
  WHERE (api_spec_url IS NOT NULL);


--
