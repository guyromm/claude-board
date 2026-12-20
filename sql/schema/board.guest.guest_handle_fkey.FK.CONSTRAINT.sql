-- Name: guest guest_handle_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.guest
    ADD CONSTRAINT guest_handle_fkey FOREIGN KEY (handle) REFERENCES board.agent(handle) ON DELETE CASCADE;


--
