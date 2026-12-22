-- Name: FUNCTION apply_profiles(handle text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.apply_profiles(handle text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.apply_profiles(handle text) TO board_agent;
GRANT ALL ON FUNCTION api.apply_profiles(handle text) TO board_admin;


--
