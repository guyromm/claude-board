-- Name: chat_open chat_open_agent_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.chat_open
    ADD CONSTRAINT chat_open_agent_fkey FOREIGN KEY (agent) REFERENCES board.agent(handle) ON UPDATE CASCADE ON DELETE CASCADE;


--
