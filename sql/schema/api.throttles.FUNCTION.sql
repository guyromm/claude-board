-- Name: throttles(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.throttles() RETURNS json
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN json_build_object(
        'idle_nudge_every', (SELECT idle_nudge_every::text FROM board.policy),
        'pm_sweep_every',   (SELECT pm_sweep_every::text FROM board.policy),
        'summary_delay',    (SELECT summary_delay::text FROM board.policy),
        'summary_every',    (SELECT summary_every::text FROM board.policy),
        'summary_pct',      (SELECT summary_pct FROM board.policy),
        'pm_notify_hourly', (SELECT pm_notify_hourly FROM board.policy),
        'auto_compact_k',   (SELECT auto_compact_k FROM board.policy),
        'agents', coalesce((SELECT json_object_agg(handle, idle_nudge_every::text) FROM board.agent
                            WHERE idle_nudge_every IS NOT NULL), '{}'::json));
END $$;


--
