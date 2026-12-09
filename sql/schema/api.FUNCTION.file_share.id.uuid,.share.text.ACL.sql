-- Name: FUNCTION file_share(id uuid, share text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_share(id uuid, share text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_share(id uuid, share text) TO board_agent;
GRANT ALL ON FUNCTION api.file_share(id uuid, share text) TO board_admin;


--
