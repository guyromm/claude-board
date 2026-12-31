-- Name: chat_open_id_seq; Type: SEQUENCE; Schema: board; Owner: -
--

ALTER TABLE board.chat_open ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME board.chat_open_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
