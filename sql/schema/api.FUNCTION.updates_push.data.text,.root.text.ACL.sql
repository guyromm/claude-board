-- Name: FUNCTION updates_push(data text, root text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.updates_push(data text, root text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.updates_push(data text, root text) TO board_agent;
GRANT ALL ON FUNCTION api.updates_push(data text, root text) TO board_admin;


--
