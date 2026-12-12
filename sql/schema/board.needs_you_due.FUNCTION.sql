-- Name: needs_you_due(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.needs_you_due() RETURNS TABLE(key text, kind text, ref text, title text, human text, urgency text, path text, at timestamp with time zone)
    LANGUAGE sql STABLE
    AS $$
    SELECT a.key, 'task', board.task_ref(t.id), t.title, t.human_reason,
           CASE t.human_level WHEN 1 THEN 'urgent' WHEN 3 THEN 'whenever' ELSE 'soon' END, a.url, a.at
    FROM board.attention a JOIN board.task t ON a.tag = 'task:' || t.id
    WHERE NOT EXISTS (SELECT 1 FROM board.hook_sent h WHERE h.key = a.key)
    UNION ALL
    SELECT a.key, 'thread', '#' || s.thread_id, m.subject, s.human_reason, 'soon', a.url, a.at
    FROM board.attention a JOIN board.thread_summary s ON a.tag = 'thread:' || s.thread_id
    JOIN board.message m ON m.id = s.thread_id
    WHERE NOT EXISTS (SELECT 1 FROM board.hook_sent h WHERE h.key = a.key)
$$;


--
