-- Name: tuned_every(interval); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.tuned_every(base interval) RETURNS interval
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT CASE WHEN base IS NULL OR base = 'infinity'::interval THEN base
                ELSE greatest(interval '30 minutes', base * (1 / (SELECT tune_h FROM board.policy))) END
$$;


--
