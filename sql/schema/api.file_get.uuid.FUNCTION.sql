-- Name: file_get(uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_get(id uuid) RETURNS json
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE f board.file;
BEGIN
    PERFORM board.require_me();
    SELECT * INTO f FROM file x WHERE x.id = file_get.id;
    IF NOT FOUND OR NOT board.file_visible(f) THEN RAISE EXCEPTION 'no file % (or not shared with you)', file_get.id USING ERRCODE = '42501'; END IF;
    RETURN json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size, 'sha256', f.sha256,
                             'b64', translate(encode(f.bytes, 'base64'), E'\n', ''));
END $$;


--
