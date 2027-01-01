-- Name: FUNCTION shared_file(share uuid, file uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.shared_file(share uuid, file uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.shared_file(share uuid, file uuid) TO board_anon;
GRANT ALL ON FUNCTION api.shared_file(share uuid, file uuid) TO board_admin;


--
