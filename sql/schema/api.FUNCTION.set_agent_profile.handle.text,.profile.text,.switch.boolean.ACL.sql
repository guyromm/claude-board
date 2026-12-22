-- Name: FUNCTION set_agent_profile(handle text, profile text, switch boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_agent_profile(handle text, profile text, switch boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_agent_profile(handle text, profile text, switch boolean) TO board_agent;
GRANT ALL ON FUNCTION api.set_agent_profile(handle text, profile text, switch boolean) TO board_admin;


--
