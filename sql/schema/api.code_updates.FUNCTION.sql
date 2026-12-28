-- Name: code_updates(); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.code_updates() RETURNS TABLE(handle text, host text, watcher_version integer, ran_at timestamp with time zone, root text, told_at timestamp with time zone, security bigint, security_since timestamp with time zone, commits bigint, commits_since timestamp with time zone, major bigint, minor bigint, offers bigint, errors bigint, items jsonb)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT a.handle, a.host, a.watcher_version, r.ran_at, r.root, r.told_at,
           count(*) FILTER (WHERE u.kind = 'audit'), min(u.first_seen) FILTER (WHERE u.kind = 'audit'),
           coalesce(sum(board.lead_count(u.value)) FILTER (WHERE u.kind = 'git'), 0), min(u.first_seen) FILTER (WHERE u.kind = 'git'),
           count(*) FILTER (WHERE u.kind = 'npm' AND u.detail = 'major'),
           count(*) FILTER (WHERE u.kind = 'pip' OR (u.kind = 'npm' AND u.detail <> 'major')),
           coalesce(sum(board.lead_count(u.value)) FILTER (WHERE u.kind = 'offer'), 0), count(*) FILTER (WHERE u.kind = 'error'),
           coalesce(jsonb_agg(jsonb_build_object('kind', u.kind, 'place', u.place, 'item', u.item, 'value', u.value, 'detail', u.detail,
                                                 'since', u.first_seen) ORDER BY u.kind, u.place, u.item) FILTER (WHERE u.kind IS NOT NULL), '[]')
      FROM agent a LEFT JOIN code_run r ON r.handle = a.handle LEFT JOIN code_update u ON u.handle = a.handle
     WHERE a.active AND a.kind = 'agent' AND board.require_me() IS NOT NULL
     GROUP BY a.handle, a.host, a.watcher_version, r.ran_at, r.root, r.told_at
$$;


--
