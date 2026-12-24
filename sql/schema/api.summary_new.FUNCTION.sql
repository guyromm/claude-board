-- Name: summary_new(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_new() RETURNS TABLE(handle text, total integer, fresh integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY SELECT a.handle, n.total, n.fresh FROM agent a, LATERAL board.summary_new(a.handle) n WHERE a.active AND a.kind = 'agent';
END $$;


--
