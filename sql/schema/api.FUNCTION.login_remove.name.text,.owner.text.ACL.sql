-- Name: FUNCTION login_remove(name text, owner text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.login_remove(name text, owner text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.login_remove(name text, owner text) TO board_agent;
GRANT ALL ON FUNCTION api.login_remove(name text, owner text) TO board_admin;


--
