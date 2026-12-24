-- Name: set_throttle(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_throttle(name text, value text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    PERFORM board.require_admin();
    CASE set_throttle.name
        WHEN 'idle_nudge_every' THEN UPDATE board.policy SET idle_nudge_every = value::interval;
        WHEN 'pm_sweep_every'   THEN UPDATE board.policy SET pm_sweep_every = value::interval;
        WHEN 'summary_delay'    THEN UPDATE board.policy SET summary_delay = value::interval;
        WHEN 'summary_every'    THEN
            IF value::interval < interval '1 hour' THEN RAISE EXCEPTION 'at most one automatic summary an hour'; END IF;
            UPDATE board.policy SET summary_every = value::interval;
        WHEN 'summary_pct'      THEN UPDATE board.policy SET summary_pct = value::integer;
        WHEN 'pm_notify_hourly' THEN UPDATE board.policy SET pm_notify_hourly = value::integer;
        WHEN 'auto_compact_k'   THEN UPDATE board.policy SET auto_compact_k = value::integer;
        WHEN 'autotune'         THEN UPDATE board.policy SET autotune = value::boolean, tune_at = NULL;
        ELSE RAISE EXCEPTION 'unknown throttle %', set_throttle.name;
    END CASE;
    RETURN api.throttles();
END $$;


--
