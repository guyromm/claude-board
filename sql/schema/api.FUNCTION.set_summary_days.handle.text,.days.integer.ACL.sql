-- Name: FUNCTION set_summary_days(handle text, days integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_summary_days(handle text, days integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_summary_days(handle text, days integer) TO board_agent;
GRANT ALL ON FUNCTION api.set_summary_days(handle text, days integer) TO board_admin;


--
