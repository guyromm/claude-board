-- Name: repo_embed repo_embed_agent_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.repo_embed
    ADD CONSTRAINT repo_embed_agent_fkey FOREIGN KEY (agent) REFERENCES board.agent(handle);


--
