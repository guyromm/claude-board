-- Name: FUNCTION file_seal(id uuid, share text, note text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_seal(id uuid, share text, note text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_seal(id uuid, share text, note text) TO board_agent;
GRANT ALL ON FUNCTION api.file_seal(id uuid, share text, note text) TO board_admin;


--
