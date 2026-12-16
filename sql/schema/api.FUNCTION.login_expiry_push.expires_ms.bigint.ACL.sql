-- Name: FUNCTION login_expiry_push(expires_ms bigint); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.login_expiry_push(expires_ms bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION api.login_expiry_push(expires_ms bigint) TO board_agent;
GRANT ALL ON FUNCTION api.login_expiry_push(expires_ms bigint) TO board_admin;


--
