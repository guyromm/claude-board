-- Name: review_retask(bigint, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.review_retask(id bigint, task text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); r board.review; tids bigint[];
BEGIN
    SELECT * INTO r FROM review x WHERE x.id = review_retask.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_retask.id; END IF;
    IF me <> r.agent AND NOT board.is_admin() THEN RAISE EXCEPTION 'review #% is %''s', r.id, r.agent USING ERRCODE = '42501'; END IF;
    SELECT array_agg(api.task_id(btrim(p))::bigint ORDER BY o) INTO tids
      FROM unnest(string_to_array(coalesce(review_retask.task, ''), ',')) WITH ORDINALITY u(p, o) WHERE btrim(p) <> '';
    IF tids IS NULL THEN RAISE EXCEPTION 'name a task: board review task ID N'; END IF;
    IF EXISTS (SELECT 1 FROM unnest(tids) x JOIN board.task t ON t.id = x WHERE t.path = '119' OR t.path LIKE '119/%') THEN
        RAISE EXCEPTION '#119 is the deploy-first rule, not a task (guy 12-08): name the feature, bug or goal task';
    END IF;
    UPDATE review x SET task_id = tids[1], task_ids = tids || x.task_ids, updated_at = now() WHERE x.id = r.id RETURNING * INTO r;
    RETURN format('review #%s filed under #%s -- %s', r.id, (SELECT t.path FROM board.task t WHERE t.id = r.task_id), board.review_url(r.id));
END $$;


--
