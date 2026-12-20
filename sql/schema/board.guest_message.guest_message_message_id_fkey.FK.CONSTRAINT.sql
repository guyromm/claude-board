-- Name: guest_message guest_message_message_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.guest_message
    ADD CONSTRAINT guest_message_message_id_fkey FOREIGN KEY (message_id) REFERENCES board.message(id) ON DELETE CASCADE;


--
