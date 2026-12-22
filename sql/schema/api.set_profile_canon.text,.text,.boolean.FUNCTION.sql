-- Name: set_profile_canon(text, text, boolean); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_profile_canon(profile text, model text, switch boolean DEFAULT true) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_admin(); m text := nullif(btrim(set_profile_canon.model), ''); a record; sent text[] := '{}'; failed text[] := '{}';
BEGIN
    IF m IS NOT NULL AND m !~ '^claude-[a-z0-9-]+$' THEN RAISE EXCEPTION 'canon must be a Claude model id, e.g. claude-opus-5-6'; END IF;
    UPDATE model_profile SET canon = m, updated_at = now(), updated_by = me WHERE name = set_profile_canon.profile;
    IF NOT FOUND THEN RAISE EXCEPTION 'no profile "%"', set_profile_canon.profile; END IF;
    IF switch AND m IS NOT NULL THEN
        FOR a IN SELECT x.handle FROM agent x WHERE x.model_profile = set_profile_canon.profile AND x.active AND x.kind = 'agent'
                   AND board.model_off_canon(x.claude_model, m) ORDER BY x.handle LOOP
            BEGIN
                PERFORM api.send_session_input(a.handle, 'model', m);
                sent := sent || a.handle;
            EXCEPTION WHEN OTHERS THEN failed := failed || (a.handle || ': ' || SQLERRM);
            END;
        END LOOP;
    END IF;
    RETURN json_build_object('profile', set_profile_canon.profile, 'canon', m, 'switching', sent, 'failed', failed);
END $_$;


--
