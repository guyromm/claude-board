-- Name: code_run; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.code_run (
    handle text NOT NULL,
    ran_at timestamp with time zone DEFAULT now() NOT NULL,
    root text,
    told_at timestamp with time zone,
    libs_told_at timestamp with time zone DEFAULT now() NOT NULL
);


--
