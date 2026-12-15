-- Name: FUNCTION instructions_push(claude_md integer, local_md integer, user_md integer, memory_md integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.instructions_push(claude_md integer, local_md integer, user_md integer, memory_md integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.instructions_push(claude_md integer, local_md integer, user_md integer, memory_md integer) TO board_agent;
GRANT ALL ON FUNCTION api.instructions_push(claude_md integer, local_md integer, user_md integer, memory_md integer) TO board_admin;


--
