-- Name: guest; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.guest (
    handle text NOT NULL,
    sees text[] NOT NULL,
    invite_code text,
    invited_by text,
    note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT guest_sees_check CHECK ((cardinality(sees) > 0))
);


--
