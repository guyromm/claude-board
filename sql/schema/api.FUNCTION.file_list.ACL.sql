-- Name: FUNCTION file_list(); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_list() FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_list() TO board_agent;
GRANT ALL ON FUNCTION api.file_list() TO board_admin;


--
