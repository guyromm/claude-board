-- Name: FUNCTION guest_scope(); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.guest_scope() FROM PUBLIC;
GRANT ALL ON FUNCTION board.guest_scope() TO board_anon;
GRANT ALL ON FUNCTION board.guest_scope() TO board_agent;
GRANT ALL ON FUNCTION board.guest_scope() TO board_admin;


--
