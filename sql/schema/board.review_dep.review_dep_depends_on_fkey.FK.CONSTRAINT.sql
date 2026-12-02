-- Name: review_dep review_dep_depends_on_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.review_dep
    ADD CONSTRAINT review_dep_depends_on_fkey FOREIGN KEY (depends_on) REFERENCES board.review(id) ON DELETE CASCADE;


--
