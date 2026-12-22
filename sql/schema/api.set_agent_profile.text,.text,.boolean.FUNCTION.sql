-- Name: set_agent_profile(text, text, boolean); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_agent_profile(handle text, profile text, switch boolean DEFAULT true) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_admin(); p model_profile; a agent; sw boolean := false;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = set_agent_profile.handle AND x.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent "%"', set_agent_profile.handle; END IF;
    IF nullif(set_agent_profile.profile, '') IS NOT NULL THEN
        SELECT * INTO p FROM model_profile x WHERE x.name = set_agent_profile.profile;
        IF NOT FOUND THEN RAISE EXCEPTION 'no profile "%"', set_agent_profile.profile; END IF;
    END IF;
    UPDATE agent SET model_profile = p.name, updated_at = now() WHERE agent.handle = a.handle;
    IF switch AND p.canon IS NOT NULL AND a.active AND board.model_off_canon(a.claude_model, p.canon) THEN
        PERFORM api.send_session_input(a.handle, 'model', p.canon); sw := true;
    END IF;
    RETURN json_build_object('handle', a.handle, 'profile', p.name, 'canon', p.canon, 'switching', sw);
END $$;


--
