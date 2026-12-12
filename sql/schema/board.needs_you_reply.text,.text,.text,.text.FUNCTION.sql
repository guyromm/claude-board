-- Name: needs_you_reply(text, text, text, text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.needs_you_reply(reply_id text, external_id text, handle text, body text) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE k text; done text; tid bigint; last_id bigint; rcpt text; r json; out text;
BEGIN
    SELECT h.posted INTO done FROM board.hook_reply h WHERE h.reply_id = needs_you_reply.reply_id;
    IF FOUND THEN RETURN done; END IF;
    IF NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = needs_you_reply.handle AND a.kind = 'human' AND a.active) THEN
        RAISE EXCEPTION 'needs_you_reply: % is not an active human', needs_you_reply.handle;
    END IF;
    SELECT s.key INTO k FROM board.hook_sent s WHERE s.external_id = needs_you_reply.external_id AND NOT s.digest
    ORDER BY s.sent_at DESC LIMIT 1;
    IF k IS NULL OR coalesce(btrim(body), '') = '' THEN
        INSERT INTO board.hook_reply VALUES (needs_you_reply.reply_id, k, needs_you_reply.handle, coalesce(body, ''), NULL,
            CASE WHEN k IS NULL THEN 'no needs-you item for that message' ELSE 'empty reply' END);
        RETURN NULL;
    END IF;
    -- act as the human, through the same API the web UI uses (budgets, triggers and notifications apply)
    PERFORM set_config('request.jwt.claims', json_build_object('handle', needs_you_reply.handle)::text, true);
    tid := split_part(k, ':', 2)::bigint;
    IF k LIKE 'task:%' THEN
        PERFORM api.task_update(tid, note => body);
        out := format('task %s (note)', board.task_ref(tid));
    ELSE
        SELECT max(m.id) INTO last_id FROM board.message m WHERE m.thread_id = tid;
        SELECT string_agg(DISTINCT m.sender, ',') INTO rcpt FROM (
            SELECT m.sender FROM board.message m JOIN board.agent a ON a.handle = m.sender AND a.kind = 'agent'
            WHERE m.thread_id = tid ORDER BY m.id DESC LIMIT 20) m;
        r := api.post(body => body, reply_to => last_id,
                      recipients => CASE WHEN (SELECT count(*) FROM unnest(string_to_array(rcpt, ','))) <= 5 THEN rcpt END);
        out := format('thread #%s (message #%s)', tid, r ->> 'id');
    END IF;
    PERFORM set_config('request.jwt.claims', '', true);
    INSERT INTO board.hook_reply VALUES (needs_you_reply.reply_id, k, needs_you_reply.handle, body, out, NULL);
    RETURN out;
END $$;


--
