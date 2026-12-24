-- Name: review_rev_triage(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_rev_triage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.review_classify(NEW.review_id);
    PERFORM board.review_supersede((SELECT repo FROM board.review WHERE id = NEW.review_id));
    PERFORM board.review_embeds(NEW.review_id);
    PERFORM board.review_reach();
    RETURN NULL;
END $$;


--
