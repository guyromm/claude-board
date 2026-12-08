-- Name: prereview_context(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.prereview_context(grp text) RETURNS text
    LANGUAGE sql STABLE
    AS $$
    SELECT format(E'== pre-review group %s%s\n%s\n', prereview_context.grp,
                  coalesce(' "' || (SELECT t.title FROM board.task t WHERE t.path = prereview_context.grp) || '"', ''),
                  coalesce('previous pre-review (' || to_char(p.saved_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"') || E'):\n' || p.summary || E'\n' || p.items::text, '(no previous pre-review)'))
        || string_agg(format(E'\n-------- !%s [%s] %s · %s · %s/%s · rev %s +%s -%s %s files%s%s\n%s%s%s',
                  r.id, r.status, r.title, r.agent, r.repo, r.branch, v.rev, v.adds, v.dels, v.files,
                  coalesce(' · deployed ' || to_char(r.deployed_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'), ''),
                  coalesce(' · decided by ' || r.decided_by || ' ' || to_char(r.decided_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'), ''),
                  coalesce(r.description, ''),
                  coalesce(E'\n>> decision note: ' || r.decision_note, ''),
                  coalesce((SELECT string_agg(format(E'\n>> comment %s (%s%s%s): %s', c.id, c.author,
                                   coalesce(' ' || c.path || ':' || c.line, ''), CASE WHEN c.resolved_at IS NOT NULL THEN ', resolved' ELSE '' END, c.body),
                                   '' ORDER BY c.created_at)
                            FROM board.review_comment c WHERE c.review_id = r.id), '')), '' ORDER BY r.id)
    FROM board.review r
    LEFT JOIN LATERAL (SELECT * FROM board.review_rev x WHERE x.review_id = r.id ORDER BY x.rev DESC LIMIT 1) v ON true
    LEFT JOIN board.review_prereview p ON p.grp = prereview_context.grp
    WHERE board.review_group(r) = prereview_context.grp
    GROUP BY p.saved_at, p.summary, p.items
$$;


--
