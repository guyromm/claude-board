-- Name: FUNCTION task_cadence(id bigint, cadence text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.task_cadence(id bigint, cadence text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.task_cadence(id bigint, cadence text) TO board_agent;
GRANT ALL ON FUNCTION api.task_cadence(id bigint, cadence text) TO board_admin;


--
