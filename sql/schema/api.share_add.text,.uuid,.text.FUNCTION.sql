-- Name: share_add(text, uuid, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.share_add(person text, file uuid DEFAULT NULL::uuid, doc text DEFAULT NULL::text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_person(); e text := lower(btrim(share_add.person)); d board.doc; s board.share;
BEGIN
    IF (share_add.file IS NULL) = (share_add.doc IS NULL) THEN RAISE EXCEPTION 'give a file or a doc'; END IF;
    IF e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'this is not an email address'; END IF;
    IF share_add.file IS NOT NULL THEN
        PERFORM 1 FROM file f WHERE f.id = share_add.file AND f.sealed_at IS NOT NULL;
        IF NOT FOUND THEN RAISE EXCEPTION 'no such file'; END IF;
        INSERT INTO share (email, file_id, shared_by) VALUES (e, share_add.file, me)
        ON CONFLICT (file_id, email) WHERE revoked_at IS NULL AND file_id IS NOT NULL DO UPDATE SET email = excluded.email RETURNING * INTO s;
    ELSE
        SELECT * INTO d FROM board.doc x WHERE x.slug = share_add.doc;
        IF NOT FOUND THEN RAISE EXCEPTION 'no such doc'; END IF;
        -- sharing again = the version of today, with the attachments of today
        INSERT INTO share (email, doc_id, doc_version, shared_by) VALUES (e, d.id, d.version, me)
        ON CONFLICT (doc_id, email) WHERE revoked_at IS NULL AND doc_id IS NOT NULL
            DO UPDATE SET doc_version = excluded.doc_version, created_at = now(), shared_by = excluded.shared_by RETURNING * INTO s;
    END IF;
    RETURN json_build_object('id', s.id, 'email', s.email);
END $_$;


--
