-- Name: FUNCTION login_check(name text, ok boolean, detail text, expires timestamp with time zone, every interval, owner text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.login_check(name text, ok boolean, detail text, expires timestamp with time zone, every interval, owner text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.login_check(name text, ok boolean, detail text, expires timestamp with time zone, every interval, owner text) TO board_agent;
GRANT ALL ON FUNCTION api.login_check(name text, ok boolean, detail text, expires timestamp with time zone, every interval, owner text) TO board_admin;


--
