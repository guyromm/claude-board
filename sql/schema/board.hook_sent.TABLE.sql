-- Name: hook_sent; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.hook_sent (
    key text NOT NULL,
    sent_at timestamp with time zone DEFAULT now() NOT NULL,
    digest boolean DEFAULT false NOT NULL,
    ok boolean DEFAULT true NOT NULL,
    error text,
    external_id text,
    resolved_at timestamp with time zone
);


--
