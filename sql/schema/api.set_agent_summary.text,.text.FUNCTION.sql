-- Name: set_agent_summary(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_agent_summary(handle text, every text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE v interval := nullif(trim(every), '')::interval;
BEGIN
    PERFORM board.require_admin();
    IF v < interval '1 hour' THEN RAISE EXCEPTION 'at most one automatic summary an hour'; END IF;
    UPDATE board.agent a SET summary_every = v WHERE a.handle = set_agent_summary.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_agent_summary.handle; END IF;
END $$;


--
