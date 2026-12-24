-- Name: set_agent_summary_pct(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_agent_summary_pct(handle text, pct text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET summary_pct = nullif(trim(set_agent_summary_pct.pct), '')::integer
     WHERE a.handle = set_agent_summary_pct.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_agent_summary_pct.handle; END IF;
END $$;


--
