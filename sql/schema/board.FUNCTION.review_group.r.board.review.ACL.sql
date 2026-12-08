-- Name: FUNCTION review_group(r board.review); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.review_group(r board.review) FROM PUBLIC;
GRANT ALL ON FUNCTION board.review_group(r board.review) TO board_agent;
GRANT ALL ON FUNCTION board.review_group(r board.review) TO board_admin;


--
