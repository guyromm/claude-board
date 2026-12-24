-- Name: FUNCTION set_agent_summary_pct(handle text, pct text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_agent_summary_pct(handle text, pct text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_agent_summary_pct(handle text, pct text) TO board_agent;
GRANT ALL ON FUNCTION api.set_agent_summary_pct(handle text, pct text) TO board_admin;


--
