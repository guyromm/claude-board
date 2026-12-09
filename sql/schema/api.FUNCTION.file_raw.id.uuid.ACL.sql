-- Name: FUNCTION file_raw(id uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_raw(id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_raw(id uuid) TO board_agent;
GRANT ALL ON FUNCTION api.file_raw(id uuid) TO board_admin;


--
