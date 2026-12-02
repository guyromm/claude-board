-- Name: review_dep review_dep_review_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.review_dep
    ADD CONSTRAINT review_dep_review_id_fkey FOREIGN KEY (review_id) REFERENCES board.review(id) ON DELETE CASCADE;


--
