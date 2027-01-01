-- Name: share share_file_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.share
    ADD CONSTRAINT share_file_id_fkey FOREIGN KEY (file_id) REFERENCES board.file(id) ON DELETE CASCADE;


--
