-- Name: review_mark(board.review); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_mark(r board.review) RETURNS timestamp with time zone
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    -- what makes a pre-review out of date: a new review or revision, a comment, or a decision by guy that says
    -- something (changes / closed, or any decision with a note). A plain approval doesn't: the verdict stands (guy 12-08).
    SELECT greatest(r.created_at,
                    (SELECT max(v.created_at) FROM board.review_rev v WHERE v.review_id = r.id),
                    (SELECT max(c.created_at) FROM board.review_comment c WHERE c.review_id = r.id),
                    CASE WHEN r.decided_at IS NOT NULL AND (r.status IN ('changes', 'closed') OR btrim(coalesce(r.decision_note, '')) <> '')
                         THEN r.decided_at END)
$$;


--
