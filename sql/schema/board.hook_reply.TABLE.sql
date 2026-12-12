-- Name: hook_reply; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.hook_reply (
    reply_id text NOT NULL,
    item_key text,
    handle text NOT NULL,
    body text NOT NULL,
    posted text,
    error text,
    at timestamp with time zone DEFAULT now() NOT NULL
);


--
