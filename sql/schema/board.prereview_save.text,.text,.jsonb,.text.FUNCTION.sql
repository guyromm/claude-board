-- Name: prereview_save(text, text, jsonb, text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.prereview_save(grp text, summary text, items jsonb, by text DEFAULT 'board'::text) RETURNS text
    LANGUAGE plpgsql
    AS $$
DECLARE m timestamptz; bad text;
BEGIN
    IF jsonb_typeof(items) <> 'object' THEN RAISE EXCEPTION 'items must be an object {"<review id>": {...}}'; END IF;
    SELECT string_agg(k, ', ') INTO bad FROM jsonb_each(items) e(k, v)
    WHERE NOT (v->>'verdict' = ANY (ARRAY['approve', 'changes', 'reject', 'wait'])) OR coalesce(btrim(v->>'note'), '') = '';
    IF bad IS NOT NULL THEN RAISE EXCEPTION 'items %: verdict must be approve|changes|reject|wait and note non-empty', bad; END IF;
    SELECT g.mark INTO m FROM board.review_groups g WHERE g.grp = prereview_save.grp;
    INSERT INTO board.review_prereview AS p (grp, summary, items, through, saved_at, saved_by)
    VALUES (prereview_save.grp, prereview_save.summary, prereview_save.items, coalesce(m, now()), now(), prereview_save.by)
    ON CONFLICT ON CONSTRAINT review_prereview_pkey DO UPDATE SET summary = EXCLUDED.summary, items = EXCLUDED.items, through = EXCLUDED.through,
                                     saved_at = now(), saved_by = EXCLUDED.saved_by;
    RETURN format('pre-review of %s saved (%s items, through %s)', prereview_save.grp, (SELECT count(*) FROM jsonb_object_keys(prereview_save.items)), coalesce(m, now()));
END $$;


--
