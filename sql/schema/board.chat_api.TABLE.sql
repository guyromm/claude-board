-- Name: chat_api; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.chat_api (
    agent text NOT NULL,
    url text NOT NULL,
    system text NOT NULL,
    live boolean DEFAULT false NOT NULL,
    CONSTRAINT chat_api_url_check CHECK ((url ~ '^https://[a-z0-9.-]+(/[A-Za-z0-9._/-]*[A-Za-z0-9])?$'::text))
);


--
