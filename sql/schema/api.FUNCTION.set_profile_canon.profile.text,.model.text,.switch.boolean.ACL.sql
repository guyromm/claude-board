-- Name: FUNCTION set_profile_canon(profile text, model text, switch boolean); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.set_profile_canon(profile text, model text, switch boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION api.set_profile_canon(profile text, model text, switch boolean) TO board_agent;
GRANT ALL ON FUNCTION api.set_profile_canon(profile text, model text, switch boolean) TO board_admin;


--
