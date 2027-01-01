-- Name: share share_shared_by_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.share
    ADD CONSTRAINT share_shared_by_fkey FOREIGN KEY (shared_by) REFERENCES board.agent(handle);


--
