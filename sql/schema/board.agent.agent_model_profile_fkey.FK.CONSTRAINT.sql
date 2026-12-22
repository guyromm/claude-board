-- Name: agent agent_model_profile_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.agent
    ADD CONSTRAINT agent_model_profile_fkey FOREIGN KEY (model_profile) REFERENCES board.model_profile(name) ON UPDATE CASCADE;


--
