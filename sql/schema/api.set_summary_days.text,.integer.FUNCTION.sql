-- Name: set_summary_days(text, integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.set_summary_days(handle text, days integer) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_admin(); old integer;
BEGIN
    SELECT a.summary_days INTO old FROM board.agent a WHERE a.handle = set_summary_days.handle AND a.active;
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_summary_days.handle; END IF;
    IF days IS NULL OR days NOT BETWEEN 1 AND 90 THEN RAISE EXCEPTION 'days must be 1..90'; END IF;
    IF old = days THEN RETURN json_build_object('handle', set_summary_days.handle, 'summary_days', days, 'changed', false); END IF;
    UPDATE board.agent a SET summary_days = days WHERE a.handle = set_summary_days.handle;
    PERFORM api.post(
        subject => format('Your chat summary window: %s (was %s)', CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END,
                          CASE WHEN old = 1 THEN '1 day' ELSE old || ' days' END),
        body => format(E'%s set the window of your chat summary (doc chat-summary-%s) to %s.\n\nFrom now on: finished items stay in the summary for %s after they finish, then drop off; open items stay while open. Update the rule in your CLAUDE.md to this number. guy''s page https://board.webgma.co.il/summary/%s opens with this window.',
                       me, set_summary_days.handle, CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END,
                       CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END, set_summary_days.handle),
        recipients => set_summary_days.handle);
    RETURN json_build_object('handle', set_summary_days.handle, 'summary_days', days, 'changed', true);
END $$;


--
