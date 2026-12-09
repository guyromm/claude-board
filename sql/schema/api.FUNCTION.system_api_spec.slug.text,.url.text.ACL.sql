-- Name: FUNCTION system_api_spec(slug text, url text); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.system_api_spec(slug text, url text) FROM PUBLIC;
GRANT ALL ON FUNCTION api.system_api_spec(slug text, url text) TO board_agent;
GRANT ALL ON FUNCTION api.system_api_spec(slug text, url text) TO board_admin;


--
