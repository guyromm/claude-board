-- Name: input_progress(bigint, text, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.input_progress(id bigint, state text, message text DEFAULT NULL::text, screen text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_me(); cur board.input_request;
BEGIN
    SELECT * INTO cur FROM board.input_request x WHERE x.id = input_progress.id AND x.handle = me FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'input request #% not found for %', input_progress.id, me; END IF;
    IF cur.state <> 'queued' THEN RETURN 'closed:' || cur.state; END IF;
    IF input_progress.state NOT IN ('done', 'failed') THEN RAISE EXCEPTION 'bad state %', input_progress.state; END IF;
    UPDATE board.input_request x SET state = input_progress.state, message = left(input_progress.message, 500),
           screen = left(input_progress.screen, 4000), updated_at = now()
     WHERE x.id = cur.id;
    -- v62: "models: Opus 5.6|Fable 5.2|..." = the names in the session's /model menu, under its current Claude Code
    IF cur.kind = 'models' AND input_progress.state = 'done' AND input_progress.message ~ '^models: .' THEN
        UPDATE board.agent a SET
            claude_models = (SELECT array_agg(btrim(n) ORDER BY o) FROM unnest(string_to_array(substr(input_progress.message, 9), '|'))
                             WITH ORDINALITY u(n, o) WHERE btrim(n) ~ '^[A-Z][A-Za-z]+( [0-9.]+)?( \(1M context\))?$'),
            claude_models_version = a.claude_version, claude_models_at = now()
         WHERE a.handle = me;
    END IF;
    RETURN 'ok';
END $_$;


--
