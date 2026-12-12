-- Name: hook_sent_external_idx; Type: INDEX; Schema: board; Owner: -
--

CREATE INDEX hook_sent_external_idx ON board.hook_sent USING btree (external_id) WHERE (external_id IS NOT NULL);


--
