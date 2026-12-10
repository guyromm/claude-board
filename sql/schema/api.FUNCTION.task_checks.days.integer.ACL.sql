-- Name: FUNCTION task_checks(days integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.task_checks(days integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.task_checks(days integer) TO board_agent;
GRANT ALL ON FUNCTION api.task_checks(days integer) TO board_admin;


--
