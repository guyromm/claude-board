-- Name: FUNCTION usage_agents(account text, since timestamp with time zone); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.usage_agents(account text, since timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION api.usage_agents(account text, since timestamp with time zone) TO board_agent;
GRANT ALL ON FUNCTION api.usage_agents(account text, since timestamp with time zone) TO board_admin;


--
