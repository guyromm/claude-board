-- Name: shared_list(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.shared_list() RETURNS json
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce(json_agg(json_build_object('id', s.id, 'title', coalesce(f.name, d.title), 'kind', CASE WHEN s.file_id IS NULL THEN 'doc' ELSE 'file' END,
                                               'shared_at', s.created_at) ORDER BY s.created_at DESC), '[]')
    FROM share s LEFT JOIN file f ON f.id = s.file_id LEFT JOIN doc d ON d.id = s.doc_id WHERE board.share_mine(s)
$$;


--
