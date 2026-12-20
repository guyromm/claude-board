-- Name: invite no_guests; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY no_guests ON board.invite USING ((( SELECT board.guest_scope() AS guest_scope) IS NULL)) WITH CHECK ((( SELECT board.guest_scope() AS guest_scope) IS NULL));


--
