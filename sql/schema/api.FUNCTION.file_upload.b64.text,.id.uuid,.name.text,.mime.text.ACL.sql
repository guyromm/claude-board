-- Name: FUNCTION file_upload(b64 text, id uuid, name text, mime text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_upload(b64 text, id uuid, name text, mime text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_upload(b64 text, id uuid, name text, mime text) TO board_agent;
GRANT ALL ON FUNCTION api.file_upload(b64 text, id uuid, name text, mime text) TO board_admin;


--
