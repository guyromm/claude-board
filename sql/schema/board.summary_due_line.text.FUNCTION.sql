-- Name: summary_due_line(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_due_line(me text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE a agent; ev interval; pct integer; last timestamptz := coalesce(board.summary_last(me), '-infinity'); why text; n record;
    midnight timestamptz := date_trunc('day', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'; d text; s text;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = me AND x.active AND x.kind = 'agent';
    IF NOT FOUND THEN RETURN NULL; END IF;
    d := to_char(midnight AT TIME ZONE 'UTC', 'YYYY-MM-DD');
    IF a.summary_asked_at > coalesce(a.summary_prompted_at, '-infinity') THEN why := 'guy asked for it now';
    ELSE
        SELECT coalesce(a.summary_every, p.summary_every), coalesce(a.summary_pct, p.summary_pct) INTO ev, pct FROM policy p;
        IF ev = 'infinity' AND pct = 0 THEN RETURN NULL; END IF;
        IF last > now() - interval '1 hour' THEN RETURN NULL; END IF;
        IF ev <> 'infinity' AND last <= now() - ev THEN
            IF me = 'board' THEN
                IF EXISTS (SELECT 1 FROM claude_msg c WHERE c.direction = 'in' AND c.author = 'guy' AND c.ts > last) THEN why := 'timer set by guy on /summaries'; END IF;
            ELSIF EXISTS (SELECT 1 FROM activity_minute m WHERE m.handle = me AND m.calls > 0 AND m.minute > last) THEN why := 'timer set by guy on /summaries';
            END IF;
        END IF;
        IF why IS NULL AND pct > 0 THEN
            SELECT * INTO n FROM board.summary_new(me);
            IF n.fresh >= 5 AND 100 * n.fresh >= pct * n.total THEN
                why := format('%s%% of the last day''s messages are new, guy''s threshold is %s%%', 100 * n.fresh / n.total, pct);
            END IF;
        END IF;
        IF why IS NULL THEN RETURN NULL; END IF;
        IF last < midnight AND EXISTS (SELECT 1 FROM activity_minute m WHERE m.handle = me AND m.calls > 0
              AND m.minute > greatest(last, midnight - interval '1 day') AND m.minute < midnight) THEN
            d := to_char((midnight AT TIME ZONE 'UTC') - interval '1 day', 'YYYY-MM-DD');
        END IF;
    END IF;
    s := 'chat-summary-' || me || CASE WHEN a.summary_days = 1 THEN '' ELSE '-' || d END;
    UPDATE agent x SET summary_prompted_at = now(), summary_prompted_slug = s WHERE x.handle = me;
    IF a.summary_days <> 1 THEN
        RETURN format('[board] your chat summary is due (%s) -- update doc %s ONCE: your chat with guy on %s (UTC day) only, %s; nothing new for guy: skip it. Shape of doc:chat-summary-board: board doc save %s -f FILE',
                      why, s, d, CASE WHEN EXISTS (SELECT 1 FROM doc x WHERE x.slug = s) THEN 'adding what changed since its last version' ELSE 'its first version' END, s);
    END IF;
    RETURN format('[board] your chat summary is due (%s) -- update doc chat-summary-%s ONCE with what changed in your chat with guy since its last version (nothing new for guy: skip it), in the shape of doc:chat-summary-board: board doc save chat-summary-%s -f FILE',
                  why, me, me);
END $$;


--
