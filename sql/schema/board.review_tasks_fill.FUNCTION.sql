-- Name: review_tasks_fill(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_tasks_fill() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.task_ids := (SELECT coalesce(array_agg(u.id ORDER BY (t.path LIKE '119/%'), u.ord), '{}') FROM (
        SELECT DISTINCT ON (v.id) v.id, v.ord FROM unnest(
            coalesce(NEW.task_ids, '{}') || coalesce(ARRAY[NEW.task_id], '{}')
            || board.review_task_refs(NEW.title || E'\n' || coalesce(NEW.description, ''))) WITH ORDINALITY v(id, ord)
        WHERE v.id IS NOT NULL ORDER BY v.id, v.ord) u JOIN board.task t ON t.id = u.id);
    RETURN NEW;
END $$;


--
