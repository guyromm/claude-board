-- Name: file_seal(uuid, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_seal(id uuid, share text DEFAULT NULL::text, note text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); f board.file;
BEGIN
    UPDATE file x SET sealed_at = now(), size = length(x.bytes), sha256 = encode(sha256(x.bytes), 'hex'),
                      shared_with = board.file_handles(file_seal.share), note = nullif(btrim(file_seal.note), '')
    WHERE x.id = file_seal.id AND x.uploaded_by = me AND x.sealed_at IS NULL RETURNING * INTO f;
    IF NOT FOUND THEN RAISE EXCEPTION 'no open upload % of yours', file_seal.id; END IF;
    RETURN format('file %s saved: %s (%s bytes, %s), sha256 %s, %s -- %s/files#%s', f.id, f.name, f.size, f.mime,
                  left(f.sha256, 16), CASE WHEN f.shared_with = '{}' THEN 'private (you + admins)' ELSE 'shared with ' || array_to_string(f.shared_with, ', ') END,
                  coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il'), f.id);
END $$;


--
