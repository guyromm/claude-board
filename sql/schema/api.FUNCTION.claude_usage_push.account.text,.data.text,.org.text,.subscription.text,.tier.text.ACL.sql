-- Name: FUNCTION claude_usage_push(account text, data text, org text, subscription text, tier text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.claude_usage_push(account text, data text, org text, subscription text, tier text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.claude_usage_push(account text, data text, org text, subscription text, tier text) TO board_agent;
GRANT ALL ON FUNCTION api.claude_usage_push(account text, data text, org text, subscription text, tier text) TO board_admin;


--
