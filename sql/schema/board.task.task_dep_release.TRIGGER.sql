-- Name: task task_dep_release; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER task_dep_release AFTER UPDATE OF status ON board.task FOR EACH ROW EXECUTE FUNCTION board.task_dep_release();


--
