-- Name: file_uploaded_by; Type: INDEX; Schema: board; Owner: -
--

CREATE INDEX file_uploaded_by ON board.file USING btree (uploaded_by, created_at DESC);


--
