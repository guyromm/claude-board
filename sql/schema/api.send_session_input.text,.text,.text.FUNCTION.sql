-- Name: send_session_input(text, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.send_session_input(handle text, kind text, value text DEFAULT NULL::text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_admin(); a board.agent; v text := nullif(btrim(send_session_input.value), ''); new_id bigint;
BEGIN
    SELECT * INTO a FROM board.agent x WHERE x.handle = send_session_input.handle;
    IF NOT FOUND OR a.kind <> 'agent' THEN RAISE EXCEPTION 'no agent "%"', send_session_input.handle; END IF;
    IF coalesce(a.watcher_version, 0) < 30 THEN
        RAISE EXCEPTION '%''s watcher (v%) is too old to answer dialogs from the board', a.handle, coalesce(a.watcher_version, 0)
            USING HINT = 'it self-upgrades within 5 minutes of a new version; answer in its tmux pane meanwhile';
    END IF;
    -- 'model' (guy 12-11): switch the session's model from /agents; the watcher (v45+) types "/model <id>" when idle
    IF send_session_input.kind = 'model' THEN
        IF coalesce(a.watcher_version, 0) < 45 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t switch models yet (needs v45)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        -- an id, or a bare alias (older Claude Code versions list only "Opus", "Sonnet", ...: guy 12-22)
        IF v IS NULL OR v !~ '^(claude-[a-z0-9-]+|opus|sonnet|haiku|fable)(\[1m\])?$' THEN RAISE EXCEPTION 'model must be a Claude model id (e.g. claude-opus-5-5) or an alias (opus, sonnet, haiku, fable)'; END IF;
    -- 'compact' (guy 12-15, quota): "/compact" typed into the idle input line, like /model (watcher v54+)
    ELSIF send_session_input.kind = 'compact' THEN
        IF coalesce(a.watcher_version, 0) < 54 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t compact yet (needs v54)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
    -- 'models' (guy 12-22): re-read the session's model list from its /model menu (watcher v62+)
    ELSIF send_session_input.kind = 'models' THEN
        IF coalesce(a.watcher_version, 0) < 62 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t read its model list yet (needs v62)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
    ELSIF a.session_state IS DISTINCT FROM 'needs_input' THEN
        RAISE EXCEPTION '%''s session shows no open dialog (%)', a.handle, coalesce(a.session_state, '?');
    END IF;
    IF send_session_input.kind = 'model' THEN NULL;
    ELSIF send_session_input.kind IN ('compact', 'models') THEN v := NULL;
    ELSIF send_session_input.kind = 'choice' THEN
        IF v IS NULL OR v !~ '^[1-9]$' THEN RAISE EXCEPTION 'choice must be one option number, 1-9'; END IF;
    -- 'pick' (guy 12-22): an option of a menu WITHOUT numbers, by its text (watcher v64+ moves the marker to it)
    ELSIF send_session_input.kind = 'pick' THEN
        IF coalesce(a.watcher_version, 0) < 65 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t pick unnumbered options yet (needs v65)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        IF v IS NULL OR length(v) > 200 OR v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'pick needs the option''s text (one line, up to 200 characters)'; END IF;
    ELSIF send_session_input.kind = 'text' THEN
        IF v IS NULL THEN RAISE EXCEPTION 'empty text'; END IF;
        IF length(v) > 2000 THEN RAISE EXCEPTION 'text is longer than 2000 characters'; END IF;
        IF v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'one line only: no newlines, tabs or control characters'; END IF;
    ELSIF send_session_input.kind = 'type' THEN
        IF coalesce(a.watcher_version, 0) < 35 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t type into a prompt yet (needs v35)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        IF v IS NULL THEN RAISE EXCEPTION 'empty text'; END IF;
        IF length(v) > 2000 THEN RAISE EXCEPTION 'text is longer than 2000 characters'; END IF;
        IF v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'one line only: no newlines, tabs or control characters'; END IF;
    ELSIF send_session_input.kind IN ('escape', 'enter') THEN
        IF send_session_input.kind = 'enter' AND coalesce(a.watcher_version, 0) < 35 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t press Enter in a prompt yet (needs v35)', a.handle, coalesce(a.watcher_version, 0);
        END IF;
        v := NULL;
    ELSE RAISE EXCEPTION 'kind must be choice, pick, text, type, enter, escape, model, compact or models';
    END IF;
    UPDATE board.input_request x SET state = 'cancelled', updated_at = now(), message = 'replaced by a newer answer'
     WHERE x.handle = a.handle AND x.state = 'queued';
    INSERT INTO board.input_request (handle, requested_by, kind, value) VALUES (a.handle, me, send_session_input.kind, v)
    RETURNING id INTO new_id;
    RETURN json_build_object('id', new_id);
END $_$;


--
