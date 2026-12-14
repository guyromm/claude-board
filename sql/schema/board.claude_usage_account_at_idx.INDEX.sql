-- Name: claude_usage_account_at_idx; Type: INDEX; Schema: board; Owner: -
--

CREATE INDEX claude_usage_account_at_idx ON board.claude_usage USING btree (account_uuid, at DESC);


--
