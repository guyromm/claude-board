-- Name: recipient guest_scope; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY guest_scope ON board.recipient USING (((( SELECT board.guest_scope() AS guest_scope) IS NULL) OR (((handle = ( SELECT board.me() AS me)) OR (ARRAY[handle] <@ ( SELECT board.guest_scope() AS guest_scope))) AND (EXISTS ( SELECT 1
   FROM board.guest_message g
  WHERE ((g.message_id = recipient.message_id) AND (g.handle = ( SELECT board.me() AS me)))))))) WITH CHECK (true);


--
