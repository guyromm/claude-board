-- Name: file_visible(board.file); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.file_visible(f board.file) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT f.sealed_at IS NOT NULL AND (f.uploaded_by = board.me() OR board.is_admin()
           OR board.me() = ANY (f.shared_with) OR 'all' = ANY (f.shared_with)
           OR EXISTS (SELECT 1 FROM board.attachment a WHERE a.file_id = f.id))
$$;


--
