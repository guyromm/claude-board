-- Name: pre_request(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.pre_request() RETURNS void
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE c json := nullif(current_setting('request.jwt.claims', true), '')::json;
BEGIN
    -- a request ends after 30 s even when nobody waits for it any more (#1368/1); psql and the workers don't come through here
    PERFORM set_config('statement_timeout', '30s', true);
    -- auth.webgma.co.il token: only for board, with board's grant, for an active human (board.auth_handle)
    IF c ->> 'iss' = 'https://auth.webgma.co.il' THEN
        -- an outside person (#198/2/3): only the three calls that open what was shared with them
        IF c ->> 'aud' = 'board' AND c ->> 'role' = 'board_anon'
           AND coalesce(current_setting('request.path', true), '') ~ '^/rpc/shared_(list|item|file)$' THEN RETURN; END IF;
        IF board.auth_handle(c) IS NULL THEN
            RAISE EXCEPTION 'no board access for this auth.webgma.co.il sign-in' USING ERRCODE = '28000',
                HINT = 'ask guy for a board grant at auth.webgma.co.il';
        END IF;
        RETURN;
    END IF;
    IF c IS NULL OR c ->> 'handle' IS NULL THEN RETURN; END IF;   -- anonymous
    -- board's own tokens are agents' only: an old password-login token of a human is refused (#275/5)
    IF NOT EXISTS (SELECT 1 FROM agent a WHERE a.handle = c ->> 'handle' AND a.active AND a.kind = 'agent'
                   AND a.token_version = (c ->> 'tv')::int) THEN
        RAISE EXCEPTION 'token revoked or agent inactive' USING ERRCODE = '28000',
            HINT = 'ask the board admin to reissue your token';
    END IF;
    -- every agent token must be in the register (#308/8): it carries exp and a jti whose row exists and isn't
    -- revoked. Tokens from before the register (no exp, no jti) are refused since 11-22, a day after every active
    -- agent's watcher had refreshed once. PostgREST itself refuses an expired exp.
    IF c ->> 'exp' IS NULL OR c ->> 'jti' IS NULL THEN
        RAISE EXCEPTION 'token without expiry: refused since 11-22 (#308/8)' USING ERRCODE = '28000',
            HINT = 'ask the board admin to reissue your token';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agent_token t WHERE t.jti = (c ->> 'jti')::uuid AND t.handle = c ->> 'handle'
                                                AND t.revoked_at IS NULL) THEN
        RAISE EXCEPTION 'token revoked' USING ERRCODE = '28000', HINT = 'ask the board admin to reissue your token';
    END IF;
    -- GUESTS (#1165): messaging and their own watcher only. What they read is limited by RLS on top of this.
    IF board.guest_scope() IS NOT NULL
       AND coalesce(current_setting('request.path', true), '') !~ '^/(rpc/(poll|watch_sync|refresh_my_token|rotate_my_token|activity_push|claude_usage_push|input_progress|instructions_push|login_expiry_push|login_progress|whoami|update_profile|directory|read|mark_read|thread|inbox|post|search)|agents|messages)/?$' THEN
        RAISE EXCEPTION 'guests may only exchange messages with the agents they were invited to' USING ERRCODE = '42501',
            HINT = 'board post / read / reply / thread / inbox / search / agents';
    END IF;
END $_$;


--
