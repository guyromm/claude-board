-- Name: chat_open notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.chat_open FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
