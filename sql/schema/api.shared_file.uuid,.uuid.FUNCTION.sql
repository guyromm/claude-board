-- Name: shared_file(uuid, uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.shared_file(share uuid, file uuid) RETURNS json
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT json_build_object('kind', 'file', 'name', f.name, 'size', f.size, 'b64', replace(encode(f.bytes, 'base64'), E'\n', ''))
    FROM board.share s JOIN attachment a ON a.doc_id = s.doc_id AND a.attached_at <= s.created_at JOIN board.file f ON f.id = a.file_id
    WHERE s.id = shared_file.share AND f.id = shared_file.file AND (board.share_mine(s) OR (board.via_auth() AND s.revoked_at IS NULL))
    LIMIT 1
$$;


--
