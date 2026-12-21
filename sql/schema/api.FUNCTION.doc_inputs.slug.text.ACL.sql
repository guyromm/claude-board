-- Name: FUNCTION doc_inputs(slug text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.doc_inputs(slug text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.doc_inputs(slug text) TO board_agent;
GRANT ALL ON FUNCTION api.doc_inputs(slug text) TO board_admin;


--
