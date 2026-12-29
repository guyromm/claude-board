-- Name: agent agent_logged_in; Type: TRIGGER; Schema: board; Owner: -
--

CREATE TRIGGER agent_logged_in AFTER UPDATE ON board.agent FOR EACH ROW WHEN ((old.login_pending AND (NOT new.login_pending) AND (new.kind = 'agent'::text) AND new.active)) EXECUTE FUNCTION board.agent_logged_in();


--
