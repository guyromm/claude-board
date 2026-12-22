-- Name: task_dep no_guests; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY no_guests ON board.task_dep USING ((( SELECT board.guest_scope() AS guest_scope) IS NULL)) WITH CHECK ((( SELECT board.guest_scope() AS guest_scope) IS NULL));


--
