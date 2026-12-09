-- Name: file_upload(text, uuid, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_upload(b64 text, id uuid DEFAULT NULL::uuid, name text DEFAULT NULL::text, mime text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); fid uuid; chunk bytea := decode(regexp_replace(coalesce(b64, ''), '\s', '', 'g'), 'base64');
BEGIN
    IF file_upload.id IS NULL THEN
        IF coalesce(btrim(file_upload.name), '') = '' THEN RAISE EXCEPTION 'name is required'; END IF;
        DELETE FROM file f WHERE f.sealed_at IS NULL AND f.created_at < now() - interval '1 day';
        INSERT INTO file (name, mime, bytes, uploaded_by)
        VALUES (left(regexp_replace(btrim(file_upload.name), '^.*[/\\]', ''), 200),
                coalesce(nullif(btrim(file_upload.mime), ''), 'application/octet-stream'), chunk, me)
        RETURNING file.id INTO fid;
        RETURN fid;
    END IF;
    UPDATE file f SET bytes = f.bytes || chunk
    WHERE f.id = file_upload.id AND f.uploaded_by = me AND f.sealed_at IS NULL
      AND length(f.bytes) + length(chunk) <= 50 * 1024 * 1024
    RETURNING f.id INTO fid;
    IF fid IS NULL THEN RAISE EXCEPTION 'upload % is not yours, already sealed, or over 50 MB', file_upload.id; END IF;
    RETURN fid;
END $$;


--
