-- Name: share_remove(uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.share_remove(id uuid) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_person(); s board.share;
BEGIN
    UPDATE share x SET revoked_at = now(), revoked_by = me WHERE x.id = share_remove.id AND x.revoked_at IS NULL RETURNING * INTO s;
    IF NOT FOUND THEN RAISE EXCEPTION 'this share is already withdrawn'; END IF;
    RETURN json_build_object('email', s.email, 'left', (SELECT count(*) FROM share x WHERE x.email = s.email AND x.revoked_at IS NULL));
END $$;


--
