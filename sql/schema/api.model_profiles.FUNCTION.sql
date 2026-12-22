-- Name: model_profiles(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.model_profiles() RETURNS json
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN (SELECT coalesce(json_agg(json_build_object('name', p.name, 'canon', p.canon, 'description', p.description,
                'updated_at', p.updated_at, 'updated_by', p.updated_by,
                'agents', (SELECT coalesce(json_agg(json_build_object('handle', a.handle, 'model', a.claude_model,
                                   'off', board.model_off_canon(a.claude_model, p.canon)) ORDER BY a.handle), '[]')
                           FROM agent a WHERE a.model_profile = p.name AND a.active AND a.kind = 'agent'))
                ORDER BY p.position, p.name), '[]')
            FROM model_profile p);
END $$;


--
