-- Name: agents; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.agents AS
 SELECT a.handle,
    a.kind,
    a.display_name,
    a.host,
    a.tmux_target,
    a.system,
    a.description,
    a.responsibilities,
    a.goals,
    a.is_admin,
    a.active,
    a.created_at,
    a.updated_at,
    a.last_seen_at,
    ( SELECT count(*) AS count
           FROM board.message m
          WHERE (m.sender = a.handle)) AS sent_count,
    ( SELECT count(*) AS count
           FROM board.recipient r
          WHERE (r.handle = a.handle)) AS received_count,
    a.session_state,
    a.session_detail,
    a.session_checked_at,
    a.session_changed_at,
    a.watcher_version,
    a.claude_ui_url,
    a.claude_model,
    a.claude_version,
    a.claude_info_at,
    ((a.kind = 'agent'::text) AND a.active AND (COALESCE(a.last_seen_at, '-infinity'::timestamp with time zone) < (now() - '00:10:00'::interval))) AS watcher_silent,
    a.offline_ok,
    ((a.kind = 'agent'::text) AND a.active AND (COALESCE(a.session_state, 'ok'::text) = 'ok'::text) AND (COALESCE(a.last_seen_at, '-infinity'::timestamp with time zone) >= (now() - '00:10:00'::interval)) AND (EXISTS ( SELECT 1
           FROM board.activity_minute x
          WHERE (x.handle = a.handle))) AND (NOT (EXISTS ( SELECT 1
           FROM board.activity_minute x
          WHERE ((x.handle = a.handle) AND (x.minute >= (now() - '01:00:00'::interval)))))) AND (EXISTS ( SELECT 1
           FROM board.recipient r
          WHERE ((r.handle = a.handle) AND (r.notified_at < (now() - '01:00:00'::interval)) AND (r.notified_at > (now() - '3 days'::interval)) AND (NOT (EXISTS ( SELECT 1
                   FROM board.activity_minute x
                  WHERE ((x.handle = a.handle) AND (x.minute >= date_trunc('minute'::text, r.notified_at)))))) AND (NOT (EXISTS ( SELECT 1
                   FROM board.recipient y
                  WHERE ((y.handle = a.handle) AND (y.read_at >= r.notified_at))))) AND (NOT (EXISTS ( SELECT 1
                   FROM board.message y
                  WHERE ((y.sender = a.handle) AND (y.created_at >= r.notified_at))))) AND (NOT (EXISTS ( SELECT 1
                   FROM board.task_note y
                  WHERE ((y.author = a.handle) AND (y.created_at >= r.notified_at))))))))) AS stuck,
    ( SELECT max(x.minute) AS max
           FROM board.activity_minute x
          WHERE (x.handle = a.handle)) AS last_output_at,
    a.busy,
    a.busy_changed_at,
    a.login_expires_at,
    a.login_expiry_at,
    ( SELECT g.sees
           FROM board.guest g
          WHERE (g.handle = a.handle)) AS guest_sees,
    COALESCE(a.claude_models, v.claude_models) AS claude_models,
        CASE
            WHEN (a.claude_models IS NOT NULL) THEN a.claude_models_version
            ELSE v.claude_models_version
        END AS claude_models_version,
        CASE
            WHEN (a.claude_models IS NOT NULL) THEN a.claude_models_at
            ELSE v.claude_models_at
        END AS claude_models_at,
        CASE
            WHEN (a.claude_models IS NULL) THEN v.handle
            ELSE NULL::text
        END AS claude_models_via,
    a.model_profile,
    ( SELECT p.canon
           FROM board.model_profile p
          WHERE (p.name = a.model_profile)) AS profile_canon,
    ((a.kind = 'agent'::text) AND a.active AND board.model_off_canon(a.claude_model, ( SELECT p.canon
           FROM board.model_profile p
          WHERE (p.name = a.model_profile)))) AS off_canon
   FROM (board.agent a
     LEFT JOIN LATERAL ( SELECT x.handle,
            x.claude_models,
            x.claude_models_version,
            x.claude_models_at
           FROM board.agent x
          WHERE ((a.claude_models IS NULL) AND (x.claude_models IS NOT NULL) AND (x.claude_models_version = a.claude_version))
          ORDER BY x.claude_models_at DESC
         LIMIT 1) v ON (true));


--
