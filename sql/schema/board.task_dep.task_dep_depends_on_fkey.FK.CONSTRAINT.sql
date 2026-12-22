-- Name: task_dep task_dep_depends_on_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.task_dep
    ADD CONSTRAINT task_dep_depends_on_fkey FOREIGN KEY (depends_on) REFERENCES board.task(id) ON DELETE CASCADE;


--
