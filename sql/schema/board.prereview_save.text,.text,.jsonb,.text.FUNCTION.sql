-- Name: prereview_save(text, text, jsonb, text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.prereview_save(grp text, summary text, items jsonb, by text DEFAULT 'board'::text) RETURNS text
    LANGUAGE plpgsql
    AS $_$
DECLARE m timestamptz; bad text; old jsonb; it record; r board.review; msg json; claims text;
BEGIN
    IF jsonb_typeof(items) <> 'object' THEN RAISE EXCEPTION 'items must be an object {"<review id>": {...}}'; END IF;
    SELECT p.items INTO old FROM board.review_prereview p WHERE p.grp = prereview_save.grp;
    SELECT string_agg(k, ', ') INTO bad FROM jsonb_each(items) e(k, v)
    WHERE NOT (v->>'verdict' = ANY (ARRAY['approve', 'changes', 'reject', 'wait'])) OR coalesce(btrim(v->>'note'), '') = '';
    IF bad IS NOT NULL THEN RAISE EXCEPTION 'items %: verdict must be approve|changes|reject|wait and note non-empty', bad; END IF;
    SELECT g.mark INTO m FROM board.review_groups g WHERE g.grp = prereview_save.grp;
    INSERT INTO board.review_prereview_version (grp, version, summary, items, through, saved_at, saved_by)
    SELECT p.grp, coalesce((SELECT max(v.version) FROM board.review_prereview_version v WHERE v.grp = p.grp), 0) + 1,
           p.summary, p.items, p.through, p.saved_at, p.saved_by
    FROM board.review_prereview p WHERE p.grp = prereview_save.grp AND p.saved_at IS NOT NULL;
    INSERT INTO board.review_prereview AS p (grp, summary, items, through, saved_at, saved_by)
    VALUES (prereview_save.grp, prereview_save.summary, prereview_save.items, coalesce(m, now()), now(), prereview_save.by)
    ON CONFLICT ON CONSTRAINT review_prereview_pkey DO UPDATE SET summary = EXCLUDED.summary, items = EXCLUDED.items, through = EXCLUDED.through,
                                     saved_at = now(), saved_by = EXCLUDED.saved_by;
    -- a verdict that newly becomes changes/reject goes to the review's agent at once, filed under its task (guy 12-13:
    -- "when a prereview results in your rejection, is the agent owning the review request notified? they should").
    -- Only on a change of verdict, so re-saving the same pre-review never sends it twice.
    claims := current_setting('request.jwt.claims', true);
    FOR it IN SELECT e.k::bigint AS id, e.v FROM jsonb_each(items) e(k, v)
              WHERE e.v->>'verdict' IN ('changes', 'reject') AND e.k ~ '^[0-9]+$'
                AND (old IS NULL OR old->e.k->>'verdict' IS DISTINCT FROM e.v->>'verdict') LOOP
        SELECT * INTO r FROM board.review x WHERE x.id = it.id;
        CONTINUE WHEN NOT FOUND OR r.status NOT IN ('open', 'changes') OR r.agent = prereview_save.by;
        PERFORM set_config('request.jwt.claims', json_build_object('handle', prereview_save.by)::text, true);
        msg := api.post(
            format('Pre-review of review #%s: %s: %s', r.id, CASE WHEN it.v->>'verdict' = 'reject' THEN 'REJECT' ELSE 'changes' END, left(r.title, 110)),
            format(E'%s''s pre-review of [review #%s](%s) (%s, branch %s) says **%s**:\n\n%s\n\n%s',
                   prereview_save.by, r.id, board.review_url(r.id), r.repo, r.branch,
                   CASE WHEN it.v->>'verdict' = 'reject' THEN 'reject' ELSE 'changes needed' END, it.v->>'note',
                   CASE WHEN it.v->>'verdict' = 'reject'
                        THEN 'guy decides; answer here if you disagree, with the facts. If you agree, revert it (live first) and close the review: board review done ' || r.id || ' --status closed.'
                        ELSE 'Fix forward (a new live change on the same branch), re-submit for a new revision, and run board review merged again. Answer here if you disagree.' END),
            r.agent, 'review');
        IF r.task_id IS NOT NULL AND msg->>'id' IS NOT NULL THEN
            INSERT INTO board.task_thread (task_id, thread_id, linked_by) VALUES (r.task_id, (msg->>'id')::bigint, prereview_save.by) ON CONFLICT DO NOTHING;
        END IF;
    END LOOP;
    PERFORM set_config('request.jwt.claims', coalesce(claims, ''), true);
    RETURN format('pre-review of %s saved (%s items, through %s)', prereview_save.grp, (SELECT count(*) FROM jsonb_object_keys(prereview_save.items)), coalesce(m, now()));
END $_$;


--
