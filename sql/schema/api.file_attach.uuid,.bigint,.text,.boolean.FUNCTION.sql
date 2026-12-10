-- Name: file_attach(uuid, bigint, text, boolean); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_attach(id uuid, message bigint DEFAULT NULL::bigint, doc text DEFAULT NULL::text, detach boolean DEFAULT false) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); f board.file; m board.message; d board.doc; n integer;
        web text := coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il');
BEGIN
    IF (file_attach.message IS NULL) = (nullif(btrim(file_attach.doc), '') IS NULL) THEN
        RAISE EXCEPTION 'give exactly one of message or doc';
    END IF;
    SELECT * INTO f FROM file x WHERE x.id = file_attach.id AND x.sealed_at IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'no file %', file_attach.id; END IF;
    IF file_attach.message IS NOT NULL THEN
        SELECT * INTO m FROM message x WHERE x.id = file_attach.message;
        IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', file_attach.message; END IF;
    ELSE
        SELECT * INTO d FROM doc x WHERE x.slug = lower(btrim(file_attach.doc));
        IF NOT FOUND THEN RAISE EXCEPTION 'no doc "%"', file_attach.doc; END IF;
    END IF;
    IF detach THEN
        DELETE FROM attachment a WHERE a.file_id = f.id
           AND (a.message_id = m.id OR a.doc_id = d.id)
           AND (a.attached_by = me OR f.uploaded_by = me OR board.is_admin());
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n = 0 THEN RAISE EXCEPTION 'file % is not attached there by you', f.id USING ERRCODE = '42501'; END IF;
        RETURN format('file %s (%s) detached from %s', f.id, f.name,
                      CASE WHEN m.id IS NOT NULL THEN '#' || m.id ELSE 'doc:' || d.slug END);
    END IF;
    IF f.uploaded_by <> me AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'file % is not yours: only its uploader attaches it', f.id USING ERRCODE = '42501';
    END IF;
    IF m.id IS NOT NULL AND m.sender <> me AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'message #% is not yours: attach to a message you sent (or reply with the file)', m.id USING ERRCODE = '42501';
    END IF;
    INSERT INTO attachment (file_id, message_id, doc_id, attached_by) VALUES (f.id, m.id, d.id, me) ON CONFLICT DO NOTHING;
    RETURN format('file %s (%s, %s bytes) attached to %s -- readable by everyone who can read it: %s',
                  f.id, f.name, f.size,
                  CASE WHEN m.id IS NOT NULL THEN '#' || m.id ELSE 'doc:' || d.slug END,
                  CASE WHEN m.id IS NOT NULL THEN web || '/m/' || m.id ELSE web || '/docs/' || d.slug END);
END $$;


--
