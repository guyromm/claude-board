-- Name: shared_item(uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.shared_item(id uuid) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE s board.share; f board.file; t text; b text; fm text;
BEGIN
    SELECT * INTO s FROM share x WHERE x.id = shared_item.id AND (board.share_mine(x) OR (board.via_auth() AND x.revoked_at IS NULL));
    IF NOT FOUND THEN RAISE EXCEPTION 'this page is not shared with you, or no longer' USING ERRCODE = '42501'; END IF;
    IF board.outsider() IS NOT NULL THEN
        UPDATE share x SET opens = x.opens + 1, last_opened_at = now(), sub = coalesce(x.sub, board.outsider() ->> 'sub') WHERE x.id = s.id;
    END IF;
    IF s.file_id IS NOT NULL THEN
        SELECT * INTO f FROM file x WHERE x.id = s.file_id;
        RETURN json_build_object('kind', 'file', 'name', f.name, 'size', f.size, 'b64', replace(encode(f.bytes, 'base64'), E'\n', ''));
    END IF;
    SELECT x.title, x.body, x.format INTO t, b, fm FROM doc x WHERE x.id = s.doc_id AND x.version = s.doc_version;
    IF NOT FOUND THEN SELECT x.title, x.body, x.format INTO t, b, fm FROM doc_version x WHERE x.doc_id = s.doc_id AND x.version = s.doc_version; END IF;
    RETURN json_build_object('kind', 'doc', 'name', t, 'format', fm, 'body', b, 'files', (
        SELECT coalesce(json_agg(json_build_object('id', x.id, 'name', x.name, 'size', x.size) ORDER BY a.attached_at), '[]')
        FROM attachment a JOIN file x ON x.id = a.file_id WHERE a.doc_id = s.doc_id AND a.attached_at <= s.created_at));
END $$;


--
