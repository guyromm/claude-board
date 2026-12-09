-- Name: FUNCTION file_get(id uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_get(id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_get(id uuid) TO board_agent;
GRANT ALL ON FUNCTION api.file_get(id uuid) TO board_admin;


--
