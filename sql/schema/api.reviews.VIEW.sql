-- Name: reviews; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.reviews AS
 SELECT r.id,
    r.agent,
    r.repo,
    r.branch,
    r.base,
    r.title,
    r.description,
    r.compare_url,
    r.task_id,
    t.path AS task_path,
    r.remote,
    COALESCE(board.remote_repo(r.remote), r.repo) AS repo_name,
    r.status,
    r.decided_by,
    r.decided_at,
    r.decision_note,
    r.merged_sha,
    r.created_at,
    r.updated_at,
    v.rev,
    v.head_sha,
    v.files,
    v.adds,
    v.dels,
    v.created_at AS rev_at,
    ( SELECT count(*) AS count
           FROM board.review_comment c
          WHERE ((c.review_id = r.id) AND (c.resolved_at IS NULL))) AS open_comments,
        CASE
            WHEN (r.merged_sha IS NOT NULL) THEN 'live'::text
            WHEN (r.status = 'closed'::text) THEN 'not_deployed'::text
            ELSE 'pending'::text
        END AS deploy_state,
    r.deploy_env,
    r.deployed_at,
    ( SELECT COALESCE(array_agg(t2.path ORDER BY k.ord), '{}'::text[]) AS "coalesce"
           FROM (unnest(r.task_ids) WITH ORDINALITY k(id, ord)
             JOIN board.task t2 ON ((t2.id = k.id)))) AS task_paths,
    ( SELECT COALESCE(array_agg(d.depends_on ORDER BY d.depends_on), '{}'::bigint[]) AS "coalesce"
           FROM board.review_dep d
          WHERE (d.review_id = r.id)) AS depends_on,
    ( SELECT COALESCE(array_agg(d.review_id ORDER BY d.review_id), '{}'::bigint[]) AS "coalesce"
           FROM board.review_dep d
          WHERE (d.depends_on = r.id)) AS needed_by,
    f.facts,
    f.risk,
    f.superseded_by,
    f.superseded_share,
    f.missing_at,
    ( SELECT COALESCE(array_agg(DISTINCT w.path ORDER BY w.path), '{}'::text[]) AS "coalesce"
           FROM ((board.task_dep x
             JOIN board.task w ON ((w.id = x.task_id)))
             JOIN board.task d ON ((d.id = x.depends_on)))
          WHERE ((x.depends_on = r.task_id) AND (w.status = 'blocked'::text) AND (d.status <> ALL (ARRAY['done'::text, 'cancelled'::text])) AND (r.status = ANY (ARRAY['open'::text, 'changes'::text, 'approved'::text])))) AS waiting_tasks
   FROM (((board.review r
     LEFT JOIN board.task t ON ((t.id = r.task_id)))
     LEFT JOIN board.review_fact f ON ((f.review_id = r.id)))
     LEFT JOIN LATERAL ( SELECT x.review_id,
            x.rev,
            x.head_sha,
            x.base_sha,
            x.diff,
            x.files,
            x.adds,
            x.dels,
            x.note,
            x.created_at
           FROM board.review_rev x
          WHERE (x.review_id = r.id)
          ORDER BY x.rev DESC
         LIMIT 1) v ON (true));


--
