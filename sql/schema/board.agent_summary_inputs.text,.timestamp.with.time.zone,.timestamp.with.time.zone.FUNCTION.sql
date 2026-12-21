-- Name: agent_summary_inputs(text, timestamp with time zone, timestamp with time zone); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.agent_summary_inputs(h text, t0 timestamp with time zone, t1 timestamp with time zone) RETURNS jsonb
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT jsonb_build_object('agent', h, 'from', coalesce(t0, t1 - interval '1 day'), 'to', t1,
        'request', (SELECT jsonb_build_object('id', m.id, 'ts', m.created_at, 'sender', m.sender, 'subject', m.subject, 'body', m.body)
                    FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = h
                    WHERE m.subject LIKE 'Your chat summary%' AND m.created_at <= t1
                      AND m.created_at > coalesce(t0, t1 - interval '1 day') - interval '1 minute'
                    ORDER BY m.id DESC LIMIT 1),
        'use', (SELECT jsonb_build_object('calls', coalesce(sum(a.calls), 0), 'tok_in', coalesce(sum(a.tok_in), 0), 'tok_out', coalesce(sum(a.tok_out), 0))
                FROM activity_minute a WHERE a.handle = h AND a.minute >= coalesce(t0, t1 - interval '1 day') AND a.minute < t1),
        'got', (SELECT count(*) FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = h
                WHERE m.created_at > coalesce(t0, t1 - interval '1 day') AND m.created_at <= t1),
        'sent', (SELECT count(*) FROM message m WHERE m.sender = h AND m.created_at > coalesce(t0, t1 - interval '1 day') AND m.created_at <= t1))
$$;


--
