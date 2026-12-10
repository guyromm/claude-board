-- Name: attachment attachment_doc_id_fkey; Type: FK CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.attachment
    ADD CONSTRAINT attachment_doc_id_fkey FOREIGN KEY (doc_id) REFERENCES board.doc(id) ON DELETE CASCADE;


--
