-- Name: review_rev review_rev_triage; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER review_rev_triage AFTER INSERT ON board.review_rev FOR EACH ROW EXECUTE FUNCTION board.review_rev_triage();


--
