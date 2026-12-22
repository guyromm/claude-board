-- Name: FUNCTION task_depend(id bigint, "on" bigint, remove boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.task_depend(id bigint, "on" bigint, remove boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.task_depend(id bigint, "on" bigint, remove boolean) TO board_agent;
GRANT ALL ON FUNCTION api.task_depend(id bigint, "on" bigint, remove boolean) TO board_admin;


--
