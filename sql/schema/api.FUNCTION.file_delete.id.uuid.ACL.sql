-- Name: FUNCTION file_delete(id uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_delete(id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_delete(id uuid) TO board_agent;
GRANT ALL ON FUNCTION api.file_delete(id uuid) TO board_admin;


--
