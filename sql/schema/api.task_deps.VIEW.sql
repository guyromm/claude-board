-- Name: task_deps; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.task_deps WITH (security_invoker='false') AS
 SELECT d.task_id,
    'depends_on'::text AS dir,
    o.id AS other_id,
    o.path AS other_path,
    o.title AS other_title,
    o.status AS other_status,
    o.assignee AS other_assignee,
    d.created_by,
    d.created_at
   FROM (board.task_dep d
     JOIN api.tasks o ON ((o.id = d.depends_on)))
  WHERE (( SELECT board.guest_scope() AS guest_scope) IS NULL)
UNION ALL
 SELECT d.depends_on AS task_id,
    'blocks'::text AS dir,
    o.id AS other_id,
    o.path AS other_path,
    o.title AS other_title,
    o.status AS other_status,
    o.assignee AS other_assignee,
    d.created_by,
    d.created_at
   FROM (board.task_dep d
     JOIN api.tasks o ON ((o.id = d.task_id)))
  WHERE (( SELECT board.guest_scope() AS guest_scope) IS NULL);


--
