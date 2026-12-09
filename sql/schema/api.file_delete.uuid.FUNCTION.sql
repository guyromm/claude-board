-- Name: file_delete(uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_delete(id uuid) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); n text;
BEGIN
    DELETE FROM file x WHERE x.id = file_delete.id AND (x.uploaded_by = me OR board.is_admin()) RETURNING x.name INTO n;
    IF n IS NULL THEN RAISE EXCEPTION 'no file % of yours', file_delete.id USING ERRCODE = '42501'; END IF;
    RETURN format('file %s (%s) deleted', file_delete.id, n);
END $$;


--
