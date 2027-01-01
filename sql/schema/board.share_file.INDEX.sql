-- Name: share_file; Type: INDEX; Schema: board; Owner: -
--

CREATE UNIQUE INDEX share_file ON board.share USING btree (file_id, email) WHERE ((revoked_at IS NULL) AND (file_id IS NOT NULL));


--
