-- Name: review_live_triage(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_live_triage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    IF NEW.merged_sha IS NOT NULL AND OLD.merged_sha IS NULL THEN PERFORM board.review_supersede(NEW.repo); END IF;
    RETURN NULL;
END $$;


--
