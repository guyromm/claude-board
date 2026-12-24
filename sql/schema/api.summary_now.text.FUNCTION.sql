-- Name: summary_now(text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_now(handle text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET summary_asked_at = now() WHERE a.handle = summary_now.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', summary_now.handle; END IF;
END $$;


--
