-- Name: task_dep_on_idx; Type: INDEX; Schema: board; Owner: -
--

CREATE INDEX task_dep_on_idx ON board.task_dep USING btree (depends_on);


--
