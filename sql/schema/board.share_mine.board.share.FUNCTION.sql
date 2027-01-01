-- Name: share_mine(board.share); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.share_mine(s board.share) RETURNS boolean
    LANGUAGE sql STABLE
    AS $$
    SELECT coalesce(s.revoked_at IS NULL AND CASE WHEN s.sub IS NULL THEN s.email = lower(c ->> 'email') ELSE s.sub = c ->> 'sub' END, false)
    FROM (SELECT board.outsider() AS c) x
$$;


--
