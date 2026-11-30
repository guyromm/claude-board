-- Name: FUNCTION watch_sync(session_state text, session_detail text, version integer, model text, claude_version text, busy boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.watch_sync(session_state text, session_detail text, version integer, model text, claude_version text, busy boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.watch_sync(session_state text, session_detail text, version integer, model text, claude_version text, busy boolean) TO board_agent;
GRANT ALL ON FUNCTION api.watch_sync(session_state text, session_detail text, version integer, model text, claude_version text, busy boolean) TO board_admin;


--
