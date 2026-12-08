-- Name: review_mark(board.review); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_mark(r board.review) RETURNS timestamp with time zone
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT greatest(r.updated_at, r.created_at,
                    (SELECT max(v.created_at) FROM board.review_rev v WHERE v.review_id = r.id),
                    (SELECT max(c.created_at) FROM board.review_comment c WHERE c.review_id = r.id))
$$;


--
