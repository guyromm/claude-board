-- Name: claude_usage claude_usage_handle_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.claude_usage
    ADD CONSTRAINT claude_usage_handle_fkey FOREIGN KEY (handle) REFERENCES board.agent(handle) ON UPDATE CASCADE ON DELETE CASCADE;


--
