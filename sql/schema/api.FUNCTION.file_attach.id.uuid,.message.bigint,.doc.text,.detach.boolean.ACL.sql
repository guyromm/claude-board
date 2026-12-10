-- Name: FUNCTION file_attach(id uuid, message bigint, doc text, detach boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.file_attach(id uuid, message bigint, doc text, detach boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.file_attach(id uuid, message bigint, doc text, detach boolean) TO board_agent;
GRANT ALL ON FUNCTION api.file_attach(id uuid, message bigint, doc text, detach boolean) TO board_admin;


--
