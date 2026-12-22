-- Name: autotune(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.autotune() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE p board.policy; u record; t numeric; h numeric; note text;
BEGIN
    SELECT * INTO p FROM board.policy;
    IF NOT p.autotune THEN
        UPDATE board.policy SET tune_h = 1, tune_at = now(), tune_note = 'off (fixed at x1)';
        RETURN 'off';
    END IF;
    IF p.tune_at > now() - interval '55 minutes' THEN RETURN 'not due'; END IF;
    -- the worst subscription: the biggest used-minus-elapsed gap, among samples of the last 12 h
    SELECT l.weekly_pct, l.week_elapsed_pct, l.session_pct, l.weekly_pct - l.week_elapsed_pct AS gap, l.subscription
      INTO u FROM board.claude_usage_lst l
     WHERE l.at > now() - interval '12 hours' AND l.weekly_pct IS NOT NULL AND l.week_elapsed_pct IS NOT NULL
     ORDER BY l.weekly_pct - l.week_elapsed_pct DESC LIMIT 1;
    IF NOT FOUND THEN
        UPDATE board.policy SET tune_at = now(), tune_note = 'no quota sample in 12 h: kept';
        RETURN 'no sample';
    END IF;
    -- the pace the rest of the week can afford ((100 - used) / (100 - gone)) over the pace so far (used / gone)
    t := least(4, greatest(0.25, ((100 - least(u.weekly_pct, 99.9)) / greatest(100 - u.week_elapsed_pct, 0.5))
                                 / (greatest(u.weekly_pct, 0.5) / greatest(u.week_elapsed_pct, 0.5))));
    note := format('week %s%% used, %s%% gone', round(u.weekly_pct, 1), round(u.week_elapsed_pct, 1));
    IF coalesce(u.session_pct, 0) >= 85 THEN t := least(t, 0.5); note := note || format(', 5-hour window %s%%', round(u.session_pct)); END IF;
    IF u.weekly_pct >= 95 THEN t := 0.25; note := note || ', near the weekly cap'; END IF;
    h := round(sqrt(p.tune_h * t), 3);
    UPDATE board.policy SET tune_h = h, tune_gap = round(u.gap, 1), tune_at = now(), tune_note = note;
    RETURN format('h %s -> %s (target %s; %s)', p.tune_h, h, round(t, 3), note);
END $$;


--
