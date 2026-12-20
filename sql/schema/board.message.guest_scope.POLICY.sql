-- Name: message guest_scope; Type: POLICY; Schema: board; Owner: -
--

CREATE POLICY guest_scope ON board.message USING (((( SELECT board.guest_scope() AS guest_scope) IS NULL) OR (sender = ( SELECT board.me() AS me)) OR (EXISTS ( SELECT 1
   FROM board.guest_message g
  WHERE ((g.message_id = message.id) AND (g.handle = ( SELECT board.me() AS me))))))) WITH CHECK (true);


--
