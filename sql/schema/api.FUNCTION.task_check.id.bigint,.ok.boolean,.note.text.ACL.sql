-- Name: FUNCTION task_check(id bigint, ok boolean, note text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.task_check(id bigint, ok boolean, note text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.task_check(id bigint, ok boolean, note text) TO board_agent;
GRANT ALL ON FUNCTION api.task_check(id bigint, ok boolean, note text) TO board_admin;


--
