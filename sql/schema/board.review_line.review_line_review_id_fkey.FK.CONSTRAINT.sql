-- Name: review_line review_line_review_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.review_line
    ADD CONSTRAINT review_line_review_id_fkey FOREIGN KEY (review_id) REFERENCES board.review(id) ON DELETE CASCADE;


--
