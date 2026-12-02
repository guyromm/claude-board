-- Name: review_done(bigint, text, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.review_done(id bigint, status text DEFAULT 'merged'::text, sha text DEFAULT NULL::text, note text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); r board.review; st text := lower(btrim(review_done.status));
BEGIN
    SELECT * INTO r FROM review x WHERE x.id = review_done.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_done.id; END IF;
    IF me <> r.agent AND NOT board.is_admin() THEN RAISE EXCEPTION 'review #% is %''s', r.id, r.agent USING ERRCODE = '42501'; END IF;
    IF st NOT IN ('merged', 'closed') THEN RAISE EXCEPTION 'status must be merged or closed'; END IF;
    -- DEPLOY FIRST, REVIEW AFTER (guy 11-30): a change goes live before guy reads it. 'merged' on a review guy hasn't
    -- approved yet records that it is live (merged_sha); the review stays open for his decision, and his approval
    -- then closes it as merged (review_decide).
    IF st = 'merged' AND r.status <> 'approved' THEN
        UPDATE review x SET merged_sha = coalesce(nullif(btrim(review_done.sha), ''), x.merged_sha, 'live'), updated_at = now(),
               deploy_env = coalesce(x.deploy_env, 'prod'), deployed_at = coalesce(x.deployed_at, now()),
               decision_note = coalesce(x.decision_note || E'\n', '') || coalesce(nullif(btrim(review_done.note), ''), '')
        WHERE x.id = r.id;
        RETURN format('review #%s recorded as live (merged %s); guy''s decision is still to come -- %s',
                      r.id, coalesce(nullif(btrim(review_done.sha), ''), r.merged_sha, '?'), board.review_url(r.id));
    END IF;
    UPDATE review x SET status = st, merged_sha = coalesce(nullif(btrim(review_done.sha), ''), x.merged_sha), updated_at = now(),
           deploy_env = CASE WHEN st = 'merged' THEN coalesce(x.deploy_env, 'prod') ELSE x.deploy_env END,
           deployed_at = CASE WHEN st = 'merged' THEN coalesce(x.deployed_at, now()) ELSE x.deployed_at END,
           decision_note = coalesce(x.decision_note || E'\n', '') || coalesce(nullif(btrim(review_done.note), ''), '')
    WHERE x.id = r.id;
    PERFORM board.review_clear_flags(r.id);
    RETURN format('review #%s %s -- %s', r.id, st, board.review_url(r.id));
END $$;


--
