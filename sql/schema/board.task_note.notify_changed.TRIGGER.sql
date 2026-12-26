-- Name: task_note notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.task_note FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
