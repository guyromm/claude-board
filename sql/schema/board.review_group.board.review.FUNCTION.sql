-- Name: review_group(board.review); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_group(r board.review) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    WITH ps AS (SELECT t.path, k.ord FROM unnest(array_prepend(r.task_id, coalesce(r.task_ids, '{}'))) WITH ORDINALITY k(id, ord)
                JOIN board.task t ON t.id = k.id)
    SELECT coalesce((SELECT path FROM ps WHERE path <> '119' AND path NOT LIKE '119/%' ORDER BY ord LIMIT 1),
                    (SELECT path FROM ps ORDER BY ord LIMIT 1), '!' || r.id)
$$;


--
