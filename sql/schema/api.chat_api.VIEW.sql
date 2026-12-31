-- Name: chat_api; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.chat_api AS
 SELECT agent,
    url,
    system
   FROM board.chat_api
  WHERE (live AND board.is_admin());


--
