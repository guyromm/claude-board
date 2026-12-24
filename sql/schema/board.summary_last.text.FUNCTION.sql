-- Name: summary_last(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_last(h text) RETURNS timestamp with time zone
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT greatest((SELECT a.summary_prompted_at FROM agent a WHERE a.handle = h AND a.summary_prompted_slug IS NOT NULL),
        (SELECT max(d.updated_at) FROM doc d WHERE d.slug IN (
            (SELECT 'chat-summary-' || h FROM agent a WHERE a.handle = h AND a.summary_days = 1),
            'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD'),
            'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC' - interval '1 day', 'YYYY-MM-DD'))))
$$;


--
