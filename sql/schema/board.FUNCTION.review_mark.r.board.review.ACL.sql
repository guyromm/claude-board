-- Name: FUNCTION review_mark(r board.review); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.review_mark(r board.review) FROM PUBLIC;
GRANT ALL ON FUNCTION board.review_mark(r board.review) TO board_agent;
GRANT ALL ON FUNCTION board.review_mark(r board.review) TO board_admin;


--
