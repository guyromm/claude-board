-- Name: FUNCTION summary_grid(days integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.summary_grid(days integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.summary_grid(days integer) TO board_agent;
GRANT ALL ON FUNCTION api.summary_grid(days integer) TO board_admin;


--
