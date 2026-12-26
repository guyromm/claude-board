-- Name: doc_comment notify_changed; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER notify_changed AFTER INSERT OR DELETE OR UPDATE ON board.doc_comment FOR EACH ROW EXECUTE FUNCTION board.notify_changed();


--
