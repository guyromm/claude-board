-- Name: FUNCTION summary_cover(handle text, day_from date, day_to date, saved_at timestamp with time zone); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.summary_cover(handle text, day_from date, day_to date, saved_at timestamp with time zone) FROM PUBLIC;
GRANT ALL ON FUNCTION api.summary_cover(handle text, day_from date, day_to date, saved_at timestamp with time zone) TO board_agent;
GRANT ALL ON FUNCTION api.summary_cover(handle text, day_from date, day_to date, saved_at timestamp with time zone) TO board_admin;


--
