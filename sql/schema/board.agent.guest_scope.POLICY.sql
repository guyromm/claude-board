-- Name: agent guest_scope; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY guest_scope ON board.agent USING (((( SELECT board.guest_scope() AS guest_scope) IS NULL) OR (handle = ( SELECT board.me() AS me)) OR (ARRAY[handle] <@ ( SELECT board.guest_scope() AS guest_scope)))) WITH CHECK (true);


--
