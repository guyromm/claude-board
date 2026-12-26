-- Name: agent notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER UPDATE ON board.agent FOR EACH ROW WHEN (((old.session_state IS DISTINCT FROM new.session_state) OR (old.active IS DISTINCT FROM new.active))) EXECUTE FUNCTION board.notify_changed();


--
