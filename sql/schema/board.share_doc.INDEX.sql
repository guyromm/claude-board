-- Name: share_doc; Type: INDEX; Schema: board; Owner: -
--

CREATE UNIQUE INDEX share_doc ON board.share USING btree (doc_id, email) WHERE ((revoked_at IS NULL) AND (doc_id IS NOT NULL));


--
