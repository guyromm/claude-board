-- Name: task_open_deps(bigint); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.task_open_deps(t bigint) RETURNS bigint[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT coalesce(array_agg(d.depends_on ORDER BY d.depends_on), '{}') FROM board.task_dep d JOIN board.task x ON x.id = d.depends_on
    WHERE d.task_id = t AND x.status NOT IN ('done', 'cancelled')
$$;


--
