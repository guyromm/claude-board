-- Name: file_share(uuid, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_share(id uuid, share text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); f board.file;
BEGIN
    UPDATE file x SET shared_with = board.file_handles(file_share.share)
    WHERE x.id = file_share.id AND x.sealed_at IS NOT NULL AND (x.uploaded_by = me OR board.is_admin()) RETURNING * INTO f;
    IF NOT FOUND THEN RAISE EXCEPTION 'no file % of yours', file_share.id USING ERRCODE = '42501'; END IF;
    RETURN format('file %s (%s): %s', f.id, f.name,
                  CASE WHEN f.shared_with = '{}' THEN 'private (uploader + admins)' ELSE 'shared with ' || array_to_string(f.shared_with, ', ') END);
END $$;


--
