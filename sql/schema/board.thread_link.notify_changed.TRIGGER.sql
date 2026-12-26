-- Name: thread_link notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.thread_link FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
