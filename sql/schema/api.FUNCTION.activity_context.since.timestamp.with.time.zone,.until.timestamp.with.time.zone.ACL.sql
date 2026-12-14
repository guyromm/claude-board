-- Name: FUNCTION activity_context(since timestamp with time zone, until timestamp with time zone); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.activity_context(since timestamp with time zone, until timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION api.activity_context(since timestamp with time zone, until timestamp with time zone) TO board_agent;
GRANT ALL ON FUNCTION api.activity_context(since timestamp with time zone, until timestamp with time zone) TO board_admin;


--
