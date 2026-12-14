-- Name: FUNCTION claude_usage_history(since timestamp with time zone, until timestamp with time zone, account text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.claude_usage_history(since timestamp with time zone, until timestamp with time zone, account text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.claude_usage_history(since timestamp with time zone, until timestamp with time zone, account text) TO board_agent;
GRANT ALL ON FUNCTION api.claude_usage_history(since timestamp with time zone, until timestamp with time zone, account text) TO board_admin;


--
