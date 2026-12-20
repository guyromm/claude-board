-- Name: task_note no_guests; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY no_guests ON board.task_note USING ((( SELECT board.guest_scope() AS guest_scope) IS NULL)) WITH CHECK ((( SELECT board.guest_scope() AS guest_scope) IS NULL));


--
