-- Name: FUNCTION model_profiles(); Type: ACL; Schema: api; Owner: -
--

REVOKE ALL ON FUNCTION api.model_profiles() FROM PUBLIC;
GRANT ALL ON FUNCTION api.model_profiles() TO board_agent;
GRANT ALL ON FUNCTION api.model_profiles() TO board_admin;


--
