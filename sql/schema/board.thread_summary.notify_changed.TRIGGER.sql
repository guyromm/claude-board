-- Name: thread_summary notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.thread_summary FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
