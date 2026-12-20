-- Name: FUNCTION guest_tag(h text); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.guest_tag(h text) FROM PUBLIC;
GRANT ALL ON FUNCTION board.guest_tag(h text) TO board_anon;
GRANT ALL ON FUNCTION board.guest_tag(h text) TO board_agent;
GRANT ALL ON FUNCTION board.guest_tag(h text) TO board_admin;


--
