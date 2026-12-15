-- Name: review review_live_triage; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER review_live_triage AFTER UPDATE OF merged_sha ON board.review FOR EACH ROW EXECUTE FUNCTION board.review_live_triage();


--
