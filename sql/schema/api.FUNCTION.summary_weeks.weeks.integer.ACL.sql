-- Name: FUNCTION summary_weeks(weeks integer); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.summary_weeks(weeks integer) FROM PUBLIC;
GRANT ALL ON FUNCTION api.summary_weeks(weeks integer) TO board_agent;
GRANT ALL ON FUNCTION api.summary_weeks(weeks integer) TO board_admin;


--
