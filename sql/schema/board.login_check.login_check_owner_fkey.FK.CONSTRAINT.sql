-- Name: login_check login_check_owner_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.login_check
    ADD CONSTRAINT login_check_owner_fkey FOREIGN KEY (owner) REFERENCES board.agent(handle);


--
