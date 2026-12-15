-- Name: login_expiry_push(bigint); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.login_expiry_push(expires_ms bigint) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    UPDATE board.agent SET login_expires_at = to_timestamp(expires_ms / 1000.0), login_expiry_at = now()
    WHERE handle = board.require_me() AND expires_ms > 0;
$$;


--
