-- Name: file_list(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_list() RETURNS api."text/plain"
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce(string_agg(format('%s  %s  %s bytes  %s  by %s  %s  %s', f.id, board.fmt_ts(f.created_at), f.size, f.mime,
                                      f.uploaded_by, CASE WHEN f.shared_with = '{}' THEN 'private' ELSE 'shared: ' || array_to_string(f.shared_with, ',') END,
                                      f.name), E'\n' ORDER BY f.created_at DESC), '(no files visible to you)')
    FROM board.file f WHERE board.require_me() IS NOT NULL AND board.file_visible(f)
$$;


--
