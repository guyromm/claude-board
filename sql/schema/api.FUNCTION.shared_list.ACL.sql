-- Name: FUNCTION shared_list(); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.shared_list() FROM PUBLIC;
GRANT ALL ON FUNCTION api.shared_list() TO board_anon;
GRANT ALL ON FUNCTION api.shared_list() TO board_admin;


--
