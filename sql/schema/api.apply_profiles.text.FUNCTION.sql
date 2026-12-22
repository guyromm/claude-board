-- Name: apply_profiles(text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.apply_profiles(handle text DEFAULT NULL::text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_admin(); a record; sent text[] := '{}'; failed text[] := '{}';
BEGIN
    FOR a IN SELECT x.handle, p.canon FROM agent x JOIN model_profile p ON p.name = x.model_profile
             WHERE x.active AND x.kind = 'agent' AND board.model_off_canon(x.claude_model, p.canon)
               AND (apply_profiles.handle IS NULL OR x.handle = apply_profiles.handle) ORDER BY x.handle LOOP
        BEGIN
            PERFORM api.send_session_input(a.handle, 'model', a.canon);
            sent := sent || a.handle;
        EXCEPTION WHEN OTHERS THEN failed := failed || (a.handle || ': ' || SQLERRM);
        END;
    END LOOP;
    RETURN json_build_object('switching', sent, 'failed', failed);
END $$;


--
