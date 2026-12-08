-- Name: FUNCTION review_retask(id bigint, task text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.review_retask(id bigint, task text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.review_retask(id bigint, task text) TO board_agent;
GRANT ALL ON FUNCTION api.review_retask(id bigint, task text) TO board_admin;


--
