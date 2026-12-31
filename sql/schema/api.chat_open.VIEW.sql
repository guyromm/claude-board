-- Name: chat_open; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.chat_open AS
 SELECT id,
    agent,
    at,
    created_at
   FROM board.chat_open
  WHERE board.is_admin();


--
