-- Name: guest_message guest_message_handle_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.guest_message
    ADD CONSTRAINT guest_message_handle_fkey FOREIGN KEY (handle) REFERENCES board.guest(handle) ON DELETE CASCADE;


--
