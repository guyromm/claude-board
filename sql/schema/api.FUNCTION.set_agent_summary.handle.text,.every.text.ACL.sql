-- Name: FUNCTION set_agent_summary(handle text, every text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_agent_summary(handle text, every text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_agent_summary(handle text, every text) TO board_agent;
GRANT ALL ON FUNCTION api.set_agent_summary(handle text, every text) TO board_admin;


--
