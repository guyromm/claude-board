-- Name: login_remove(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.login_remove(name text, owner text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); o text := coalesce(nullif(btrim(login_remove.owner), ''), me);
BEGIN
    DELETE FROM board.login_check l WHERE l.owner = o AND l.name = login_remove.name
       AND (o = me OR l.checked_by = me OR board.is_admin() OR me = (SELECT pm FROM policy));
    IF NOT FOUND THEN RAISE EXCEPTION 'no login %/% that you may remove', o, login_remove.name; END IF;
    RETURN format('login %s/%s removed', o, login_remove.name);
END $$;


--
