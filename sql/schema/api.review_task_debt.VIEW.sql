-- Name: review_task_debt; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.review_task_debt AS
 SELECT agent,
    count(*) AS reviews,
    count(*) FILTER (WHERE (task_id IS NULL)) AS no_task,
    count(*) FILTER (WHERE ((task_id IS NOT NULL) AND (branch !~ (('(^|[^0-9])'::text || replace(task_path, '/'::text, '-'::text)) || '([^0-9]|$)'::text)))) AS branch_without_task_id,
    count(*) FILTER (WHERE ((status = ANY (ARRAY['open'::text, 'approved'::text, 'changes'::text])) AND (task_id IS NULL))) AS open_no_task
   FROM api.reviews a
  GROUP BY agent;


--
