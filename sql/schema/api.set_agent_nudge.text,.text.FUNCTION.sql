-- Name: set_agent_nudge(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_agent_nudge(handle text, every text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET idle_nudge_every = nullif(trim(every), '')::interval WHERE a.handle = set_agent_nudge.handle;
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent %', set_agent_nudge.handle; END IF;
    RETURN api.throttles();
END $$;


--
