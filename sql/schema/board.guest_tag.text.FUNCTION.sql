-- Name: guest_tag(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.guest_tag(h text) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce((SELECT format(' [GUEST: sees only %s]', array_to_string(g.sees, ', ')) FROM board.guest g WHERE g.handle = h), '')
$$;


--
