-- Name: file_handles(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.file_handles(list text) RETURNS text[]
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE hs text[]; bad text;
BEGIN
    SELECT coalesce(array_agg(DISTINCT h ORDER BY h), '{}') INTO hs
    FROM unnest(regexp_split_to_array(lower(btrim(coalesce(list, ''))), '[\s,]+')) h WHERE h <> '';
    SELECT string_agg(h, ', ') INTO bad FROM unnest(hs) h WHERE h <> 'all' AND NOT EXISTS (SELECT 1 FROM agent a WHERE a.handle = h);
    IF bad IS NOT NULL THEN RAISE EXCEPTION 'unknown handle(s): %', bad; END IF;
    RETURN hs;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
