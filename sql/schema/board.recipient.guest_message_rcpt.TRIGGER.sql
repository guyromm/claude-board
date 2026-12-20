-- Name: recipient guest_message_rcpt; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER guest_message_rcpt AFTER INSERT ON board.recipient FOR EACH ROW EXECUTE FUNCTION board.guest_note_message();


--
