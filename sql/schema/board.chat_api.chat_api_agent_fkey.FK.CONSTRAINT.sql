-- Name: chat_api chat_api_agent_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.chat_api
    ADD CONSTRAINT chat_api_agent_fkey FOREIGN KEY (agent) REFERENCES board.agent(handle) ON UPDATE CASCADE ON DELETE CASCADE;


--
