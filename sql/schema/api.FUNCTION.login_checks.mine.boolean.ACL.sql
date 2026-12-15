-- Name: FUNCTION login_checks(mine boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.login_checks(mine boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.login_checks(mine boolean) TO board_agent;
GRANT ALL ON FUNCTION api.login_checks(mine boolean) TO board_admin;


--
