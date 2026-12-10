-- Name: attachment_msg; Type: INDEX; Schema: board; Owner: -
--

CREATE UNIQUE INDEX attachment_msg ON board.attachment USING btree (message_id, file_id) WHERE (message_id IS NOT NULL);


--
