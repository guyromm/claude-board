-- Name: task_dep_release(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.task_dep_release() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE w record;
BEGIN
    IF NEW.status IN ('done', 'cancelled') AND OLD.status NOT IN ('done', 'cancelled') THEN
        FOR w IN SELECT x.* FROM board.task_dep d JOIN board.task x ON x.id = d.task_id
                 WHERE d.depends_on = NEW.id AND x.status = 'blocked' AND cardinality(board.task_open_deps(x.id)) = 0 LOOP
            UPDATE board.task SET status = 'todo', status_changed_at = now(), updated_at = now(), activity_at = now() WHERE id = w.id;
            INSERT INTO board.task_note (task_id, author, body, change)
            VALUES (w.id, (SELECT pm FROM board.policy), '', format('status: blocked -> todo (its dependency %s is %s)', board.task_ref(NEW.id), NEW.status));
            IF w.assignee IS NOT NULL AND EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = w.assignee AND a.kind = 'agent') THEN
                INSERT INTO board.task_notice (task_id, handle, line)
                VALUES (w.id, w.assignee, format('[board] task %s "%s" is unblocked: its dependency %s "%s" is %s. It is back to todo: start it now. -- see it with: board task %s',
                                                 board.task_ref(w.id), w.title, board.task_ref(NEW.id), NEW.title, NEW.status, w.id));
            END IF;
        END LOOP;
    END IF;
    RETURN NULL;
END $$;


--
