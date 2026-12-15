-- Name: review_fact review_fact_review_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.review_fact
    ADD CONSTRAINT review_fact_review_id_fkey FOREIGN KEY (review_id) REFERENCES board.review(id) ON DELETE CASCADE;


--
