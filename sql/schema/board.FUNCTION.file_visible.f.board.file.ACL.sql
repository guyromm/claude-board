-- Name: FUNCTION file_visible(f board.file); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.file_visible(f board.file) FROM PUBLIC;
GRANT ALL ON FUNCTION board.file_visible(f board.file) TO board_agent;
GRANT ALL ON FUNCTION board.file_visible(f board.file) TO board_admin;


--
