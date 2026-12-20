-- Name: FUNCTION create_invite(note text, max_uses integer, valid_days integer, guest_sees text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.create_invite(note text, max_uses integer, valid_days integer, guest_sees text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.create_invite(note text, max_uses integer, valid_days integer, guest_sees text) TO board_admin;


--
