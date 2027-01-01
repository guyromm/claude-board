-- Name: FUNCTION share_remove(id uuid); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.share_remove(id uuid) FROM PUBLIC;
GRANT ALL ON FUNCTION api.share_remove(id uuid) TO board_admin;


--
