-- Name: summary_new(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_new(h text, OUT total integer, OUT fresh integer) RETURNS record
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE t timestamptz; t0 timestamptz := now() - interval '24 hours';
BEGIN
    SELECT greatest(a.summary_prompted_at, d.updated_at) INTO t
      FROM agent a LEFT JOIN doc d ON d.slug = 'chat-summary-' || a.handle WHERE a.handle = h;
    t := coalesce(t, '-infinity');
    IF h = 'board' THEN
        SELECT count(*), count(*) FILTER (WHERE c.ts > t) INTO total, fresh FROM claude_msg c WHERE c.direction IN ('in', 'out') AND c.ts > t0;
    ELSE
        SELECT count(*), count(*) FILTER (WHERE m.created_at > t) INTO total, fresh FROM message m
         WHERE m.created_at > t0 AND (m.sender = h OR EXISTS (SELECT 1 FROM recipient r WHERE r.message_id = m.id AND r.handle = h));
    END IF;
END $$;


--
