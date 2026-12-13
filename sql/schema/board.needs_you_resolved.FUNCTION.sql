-- Name: needs_you_resolved(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.needs_you_resolved() RETURNS TABLE(key text, external_id text, sent_at timestamp with time zone)
    LANGUAGE sql STABLE
    AS $$
    SELECT h.key, h.external_id, h.sent_at FROM board.hook_sent h
    WHERE h.external_id IS NOT NULL AND h.ok AND NOT h.digest AND h.resolved_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM board.attention a WHERE a.key = h.key)
    ORDER BY h.sent_at
$$;


--
