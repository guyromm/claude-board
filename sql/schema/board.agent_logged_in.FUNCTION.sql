-- Name: agent_logged_in(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.agent_logged_in() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE pm text := (SELECT p.pm FROM board.policy p); n integer;
BEGIN
    IF pm IS NULL OR pm = NEW.handle THEN RETURN NULL; END IF;
    SELECT count(*) INTO n FROM board.task t WHERE t.assignee = NEW.handle AND t.status IN ('todo', 'doing');
    INSERT INTO board.task_notice (task_id, handle, line)
    VALUES (NULL, pm, format('[board] agent %s@%s is logged in%s, %s open task%s -- check that it has its first job: board tasks --assignee %s',
                             NEW.handle, coalesce(NEW.host, '?'),
                             CASE WHEN NEW.created_at > now() - interval '7 days' THEN ' (new agent)' ELSE ' again' END,
                             n, CASE WHEN n = 1 THEN '' ELSE 's' END, NEW.handle));
    RETURN NULL;
END $$;


--
