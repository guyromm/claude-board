-- Name: FUNCTION tuned_every(base interval); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.tuned_every(base interval) FROM PUBLIC;
GRANT ALL ON FUNCTION board.tuned_every(base interval) TO board_agent;
GRANT ALL ON FUNCTION board.tuned_every(base interval) TO board_admin;


--
