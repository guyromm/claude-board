-- Name: FUNCTION model_off_canon(m text, canon text); Type: ACL; Schema: board; Owner: -
--

REVOKE ALL ON FUNCTION board.model_off_canon(m text, canon text) FROM PUBLIC;
GRANT ALL ON FUNCTION board.model_off_canon(m text, canon text) TO board_anon;
GRANT ALL ON FUNCTION board.model_off_canon(m text, canon text) TO board_agent;
GRANT ALL ON FUNCTION board.model_off_canon(m text, canon text) TO board_admin;


--
