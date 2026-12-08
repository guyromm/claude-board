-- Name: prereview_prompt(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.prereview_prompt() RETURNS text
    LANGUAGE plpgsql
    AS $$
DECLARE d record; ttl text;
BEGIN
    UPDATE board.policy SET prereview_checked_at = now()
    WHERE coalesce(prereview_checked_at, '-infinity') < now() - interval '1 minute';
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF EXISTS (SELECT 1 FROM board.review_prereview p WHERE p.prompted_at > now() - interval '45 minutes'
               AND (p.saved_at IS NULL OR p.saved_at < p.prompted_at)) THEN RETURN NULL; END IF;
    -- guy's decisions since the last pre-review (changes / closed / with a note) come first and skip the quiet delay:
    -- board re-weighs the group's other reviews in their light (guy 12-08)
    SELECT g.*, dec.line INTO d FROM board.review_groups g
    LEFT JOIN LATERAL (
        SELECT string_agg(format('%s %s !%s%s', r.decided_by,
                   CASE r.status WHEN 'changes' THEN 'requested changes on' WHEN 'closed' THEN 'closed' ELSE 'approved' END,
                   r.id, coalesce(': "' || left(regexp_replace(nullif(btrim(r.decision_note), ''), '\s+', ' ', 'g'), 200) || '"', '')), '; ' ORDER BY r.decided_at) AS line
        FROM board.review r
        WHERE r.id = ANY (g.all_ids) AND r.decided_at > coalesce(g.through, now() - interval '1 day')   -- never pre-reviewed: only fresh decisions
          AND (r.status IN ('changes', 'closed') OR btrim(coalesce(r.decision_note, '')) <> '')) dec ON true
    WHERE g.mark > coalesce(g.through, '-infinity')
      AND (dec.line IS NOT NULL OR g.mark < now() - (SELECT prereview_delay FROM board.policy))
      AND (g.prompted_mark IS NULL OR g.prompted_mark < g.mark OR g.prompted_at < now() - interval '6 hours')
    ORDER BY (dec.line IS NOT NULL) DESC, (g.through IS NOT NULL) DESC, g.mark LIMIT 1;   -- guy's decisions, then re-reviews, then the oldest
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO board.review_prereview AS p (grp, prompted_at, prompted_mark) VALUES (d.grp, now(), d.mark)
    ON CONFLICT ON CONSTRAINT review_prereview_pkey DO UPDATE SET prompted_at = now(), prompted_mark = EXCLUDED.prompted_mark;
    SELECT t.title INTO ttl FROM board.task t WHERE t.path = d.grp;
    RETURN format('[board] pre-review %s group %s%s: %s open (%s), %s in the group%s -- read: ./prereview.sh show %s ; then save: ./prereview.sh save %s FILE.json ({"summary": md, "items": {"<id>": {"verdict": "approve|changes|reject|wait", "note": md}}}; one item per open review)',
                  CASE WHEN d.through IS NULL THEN 'due:' ELSE 'out of date:' END,
                  CASE WHEN d.grp LIKE '!%' THEN d.grp ELSE '#' || d.grp END, coalesce(' "' || left(ttl, 80) || '"', ''),
                  cardinality(d.open_ids), (SELECT string_agg('!' || x, ' ') FROM unnest(d.open_ids) x), cardinality(d.all_ids),
                  coalesce('. ' || d.line || ' -- re-weigh the other reviews in its light', ''),
                  quote_literal(d.grp), quote_literal(d.grp));
END $$;


--
