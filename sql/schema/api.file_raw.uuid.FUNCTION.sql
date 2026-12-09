-- Name: file_raw(uuid); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.file_raw(id uuid) RETURNS api."text/plain"
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT (api.file_get(file_raw.id) ->> 'b64')
$$;


--
