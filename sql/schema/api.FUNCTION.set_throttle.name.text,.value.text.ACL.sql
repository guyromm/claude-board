-- Name: FUNCTION set_throttle(name text, value text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_throttle(name text, value text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_throttle(name text, value text) TO board_agent;
GRANT ALL ON FUNCTION api.set_throttle(name text, value text) TO board_admin;


--
