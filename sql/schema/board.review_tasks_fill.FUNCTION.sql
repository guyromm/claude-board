-- Name: review_tasks_fill(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_tasks_fill() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- #119 (the "deploy first, then submit" rule and its per-agent standing subtasks) is a directive, not a feature:
    -- a review never files under it (guy 12-08: "tasks denote features or milestones or bugs or concrete goals")
    NEW.task_ids := (SELECT coalesce(array_agg(u.id ORDER BY u.ord), '{}') FROM (
        SELECT DISTINCT ON (v.id) v.id, v.ord FROM unnest(
            coalesce(NEW.task_ids, '{}') || coalesce(ARRAY[NEW.task_id], '{}')
            || board.review_task_refs(NEW.title || E'\n' || coalesce(NEW.description, ''))) WITH ORDINALITY v(id, ord)
        WHERE v.id IS NOT NULL ORDER BY v.id, v.ord) u JOIN board.task t ON t.id = u.id
        WHERE t.path <> '119' AND t.path NOT LIKE '119/%');
    IF NEW.task_id IS NOT NULL AND NOT (NEW.task_id = ANY (NEW.task_ids)) THEN NEW.task_id := NEW.task_ids[1]; END IF;
    RETURN NEW;
END $$;


--
