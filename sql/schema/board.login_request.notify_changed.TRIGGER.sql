-- Name: login_request notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.login_request FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
