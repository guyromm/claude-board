-- Name: FUNCTION share_add(person text, file uuid, doc text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.share_add(person text, file uuid, doc text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.share_add(person text, file uuid, doc text) TO board_admin;


--
