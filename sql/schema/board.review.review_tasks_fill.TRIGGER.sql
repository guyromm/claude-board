-- Name: review review_tasks_fill; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER review_tasks_fill BEFORE INSERT OR UPDATE OF title, description, task_id, task_ids ON board.review FOR EACH ROW EXECUTE FUNCTION board.review_tasks_fill();


--
