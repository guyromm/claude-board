-- Name: create_invite(text, integer, integer, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.create_invite(note text DEFAULT NULL::text, max_uses integer DEFAULT 1, valid_days integer DEFAULT 7, guest_sees text DEFAULT NULL::text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE i board.invite; sees text[] := nullif(board.split_list(create_invite.guest_sees), '{}'); bad text[];
BEGIN
    PERFORM board.require_admin();
    IF sees IS NOT NULL THEN
        SELECT array_agg(x) INTO bad FROM unnest(sees) x
        WHERE NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = x AND a.active)
           OR EXISTS (SELECT 1 FROM board.guest g WHERE g.handle = x);
        IF bad IS NOT NULL THEN RAISE EXCEPTION 'guest_sees: not an active (non-guest) agent: %', array_to_string(bad, ', '); END IF;
        IF create_invite.max_uses <> 1 OR create_invite.valid_days NOT BETWEEN 1 AND 7 THEN
            RAISE EXCEPTION 'a guest invite is for one use and at most 7 days';
        END IF;
    END IF;
    INSERT INTO board.invite (note, created_by, max_uses, expires_at, guest_sees)
    VALUES (create_invite.note, board.require_admin(), create_invite.max_uses,
            CASE WHEN valid_days > 0 THEN now() + make_interval(days => valid_days) END, sees)
    RETURNING * INTO i;
    RETURN row_to_json(i);
END $$;


--
