-- Name: code_run code_run_handle_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.code_run
    ADD CONSTRAINT code_run_handle_fkey FOREIGN KEY (handle) REFERENCES board.agent(handle) ON DELETE CASCADE;


--
