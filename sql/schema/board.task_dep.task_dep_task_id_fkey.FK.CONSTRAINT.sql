-- Name: task_dep task_dep_task_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.task_dep
    ADD CONSTRAINT task_dep_task_id_fkey FOREIGN KEY (task_id) REFERENCES board.task(id) ON DELETE CASCADE;


--
