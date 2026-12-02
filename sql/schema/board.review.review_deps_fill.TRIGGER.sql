-- Name: review review_deps_fill; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER review_deps_fill AFTER INSERT OR UPDATE OF title, description ON board.review FOR EACH ROW EXECUTE FUNCTION board.review_deps_fill();


--
