-- Name: attachment_file; Type: INDEX; Schema: board; Owner: -
--

CREATE INDEX attachment_file ON board.attachment USING btree (file_id);


--
