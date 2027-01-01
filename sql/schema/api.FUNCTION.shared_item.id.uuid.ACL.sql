-- Name: FUNCTION shared_item(id uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.shared_item(id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.shared_item(id uuid) TO board_anon;
GRANT ALL ON FUNCTION api.shared_item(id uuid) TO board_admin;


--
