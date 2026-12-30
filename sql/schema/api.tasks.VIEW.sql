-- Name: tasks; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.tasks AS
 SELECT t.id,
    t.parent_id,
    t.title,
    t.description,
    t.status,
    t.assignee,
    t.created_by,
    (t.check_every)::text AS check_every,
    t.due_at,
    t.needs_human,
    t.human_reason,
    t."position",
    t.created_at,
    t.updated_at,
    t.status_changed_at,
    t.activity_at,
    t.pm_prompted_at,
    ((t.status <> ALL (ARRAY['done'::text, 'cancelled'::text])) AND (t.activity_at < (now() - t.check_every))) AS overdue_checkin,
    ( SELECT count(*) AS count
           FROM board.task c
          WHERE ((c.parent_id = t.id) AND (c.status <> 'cancelled'::text))) AS subtasks,
    ( SELECT count(*) AS count
           FROM board.task c
          WHERE ((c.parent_id = t.id) AND (c.status = 'done'::text))) AS subtasks_done,
    COALESCE(( SELECT array_agg(x.thread_id ORDER BY x.thread_id) AS array_agg
           FROM board.task_thread x
          WHERE (x.task_id = t.id)), '{}'::bigint[]) AS threads,
    ( SELECT count(*) AS count
           FROM board.task_note n
          WHERE (n.task_id = t.id)) AS notes,
    ( SELECT n.body
           FROM board.task_note n
          WHERE ((n.task_id = t.id) AND (n.body <> ''::text))
          ORDER BY n.id DESC
         LIMIT 1) AS last_note,
    t.path,
    t.umbrella,
    t.kind,
    t.slug,
    t.url,
    t.system,
    board.task_project(t.id) AS project_id,
    ( SELECT i.system
           FROM board.system_instance i
          WHERE (i.agent = t.assignee)
          ORDER BY i.system
         LIMIT 1) AS assignee_system,
    t.human_level,
    t.cadence,
    t.last_check_at,
    t.last_check_ok,
    t.last_check_by,
    COALESCE(((t.status = 'ongoing'::text) AND (t.owner_prompted_at < (now() - GREATEST('02:00:00'::interval, (t.check_every / (4)::double precision)))) AND (COALESCE(t.last_check_at, '-infinity'::timestamp with time zone) < t.owner_prompted_at)), false) AS check_late,
    h.human_since,
    h.human_reworded_at
   FROM (board.task t
     LEFT JOIN LATERAL ( SELECT min(n.created_at) AS human_since,
            max(n.created_at) AS human_reworded_at
           FROM board.task_note n
          WHERE ((n.task_id = t.id) AND (n.change ~ 'escalated to the human: '::text) AND (n.id > COALESCE(( SELECT max(e.id) AS max
                   FROM board.task_note e
                  WHERE ((e.task_id = t.id) AND (e.change ~ '(escalation answered by |escalation cleared)'::text))), (0)::bigint)))) h ON (t.needs_human));


--
