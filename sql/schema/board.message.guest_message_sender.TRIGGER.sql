-- Name: message guest_message_sender; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER guest_message_sender AFTER INSERT ON board.message FOR EACH ROW EXECUTE FUNCTION board.guest_note_message();


--
