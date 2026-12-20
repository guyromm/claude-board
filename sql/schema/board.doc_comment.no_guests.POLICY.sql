-- Name: doc_comment no_guests; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY no_guests ON board.doc_comment USING ((( SELECT board.guest_scope() AS guest_scope) IS NULL)) WITH CHECK ((( SELECT board.guest_scope() AS guest_scope) IS NULL));


--
