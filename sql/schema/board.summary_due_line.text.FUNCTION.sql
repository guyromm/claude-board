-- Name: summary_due_line(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_due_line(me text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE a agent; ev interval; last timestamptz; asked boolean;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = me AND x.active AND x.kind = 'agent';
    IF NOT FOUND THEN RETURN NULL; END IF;
    asked := a.summary_asked_at IS NOT NULL AND a.summary_asked_at > coalesce(a.summary_prompted_at, '-infinity');
    IF NOT asked THEN
        ev := coalesce(a.summary_every, (SELECT summary_every FROM policy));
        IF ev = 'infinity' THEN RETURN NULL; END IF;
        SELECT greatest(a.summary_prompted_at, (SELECT d.updated_at FROM doc d WHERE d.slug = 'chat-summary-' || me)) INTO last;
        IF last > now() - ev THEN RETURN NULL; END IF;
        IF me = 'board' THEN
            IF NOT EXISTS (SELECT 1 FROM claude_msg c WHERE c.direction = 'in' AND c.author = 'guy' AND c.ts > coalesce(last, '-infinity')) THEN RETURN NULL; END IF;
        ELSIF NOT EXISTS (SELECT 1 FROM activity_minute m WHERE m.handle = me AND m.calls > 0 AND m.minute > coalesce(last, '-infinity')) THEN RETURN NULL;
        END IF;
    END IF;
    UPDATE agent x SET summary_prompted_at = now() WHERE x.handle = me;
    RETURN format('[board] your chat summary is due (%s) -- update doc chat-summary-%s ONCE with what changed in your chat with guy since its last version (nothing new for guy: skip it), in the shape of doc:chat-summary-board: board doc save chat-summary-%s -f FILE',
                  CASE WHEN asked THEN 'guy asked for it now' ELSE 'schedule set by guy on /summaries' END, me, me);
END $$;


--
