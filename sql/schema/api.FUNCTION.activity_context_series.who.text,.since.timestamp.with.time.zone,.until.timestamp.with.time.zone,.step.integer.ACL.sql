-- Name: FUNCTION activity_context_series(who text, since timestamp with time zone, until timestamp with time zone, step integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.activity_context_series(who text, since timestamp with time zone, until timestamp with time zone, step integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.activity_context_series(who text, since timestamp with time zone, until timestamp with time zone, step integer) TO board_agent;
GRANT ALL ON FUNCTION api.activity_context_series(who text, since timestamp with time zone, until timestamp with time zone, step integer) TO board_admin;


--
