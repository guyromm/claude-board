-- Name: summary_new(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_new(h text, OUT total integer, OUT fresh integer) RETURNS record
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE t timestamptz; t0 timestamptz := date_trunc('day', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'; today text; a agent;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = h;
    today := 'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD');
    SELECT greatest(max(d.updated_at), CASE WHEN a.summary_prompted_slug IN (today, CASE WHEN a.summary_days = 1 THEN 'chat-summary-' || h END) THEN a.summary_prompted_at END)
      INTO t FROM doc d WHERE d.slug IN (today, CASE WHEN a.summary_days = 1 THEN 'chat-summary-' || h END);
    t := coalesce(t, '-infinity');
    IF h = 'board' THEN
        SELECT count(*), count(*) FILTER (WHERE c.ts > t) INTO total, fresh FROM claude_msg c WHERE c.direction IN ('in', 'out') AND c.ts >= t0;
    ELSE
        SELECT count(*), count(*) FILTER (WHERE m.created_at > t) INTO total, fresh FROM message m
         WHERE m.created_at >= t0 AND (m.sender = h OR EXISTS (SELECT 1 FROM recipient r WHERE r.message_id = m.id AND r.handle = h));
    END IF;
END $$;


--
