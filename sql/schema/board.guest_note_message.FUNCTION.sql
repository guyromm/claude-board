-- Name: guest_note_message(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.guest_note_message() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    IF TG_TABLE_NAME = 'message' THEN
        INSERT INTO board.guest_message SELECT g.handle, NEW.id FROM board.guest g WHERE g.handle = NEW.sender ON CONFLICT DO NOTHING;
    ELSE
        INSERT INTO board.guest_message SELECT g.handle, NEW.message_id FROM board.guest g WHERE g.handle = NEW.handle ON CONFLICT DO NOTHING;
    END IF;
    RETURN NULL;
END $$;


--
