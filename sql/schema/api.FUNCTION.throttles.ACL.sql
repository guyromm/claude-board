-- Name: FUNCTION throttles(); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.throttles() FROM PUBLIC;
GRANT ALL ON FUNCTION api.throttles() TO board_agent;
GRANT ALL ON FUNCTION api.throttles() TO board_admin;


--
