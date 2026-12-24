-- Name: FUNCTION summary_now(handle text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.summary_now(handle text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.summary_now(handle text) TO board_agent;
GRANT ALL ON FUNCTION api.summary_now(handle text) TO board_admin;


--
