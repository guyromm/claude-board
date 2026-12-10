-- Name: attachment_doc; Type: INDEX; Schema: board; Owner: -
--

CREATE UNIQUE INDEX attachment_doc ON board.attachment USING btree (doc_id, file_id) WHERE (doc_id IS NOT NULL);


--
