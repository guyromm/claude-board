-- Name: chat_open; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.chat_open (
    id bigint NOT NULL,
    agent text NOT NULL,
    at text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chat_open_at_check CHECK ((at ~ '^(m?[0-9]+|messages)?$'::text))
);


--
