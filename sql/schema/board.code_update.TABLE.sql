-- Name: code_update; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.code_update (
    handle text NOT NULL,
    kind text NOT NULL,
    place text NOT NULL,
    item text NOT NULL,
    value text DEFAULT ''::text NOT NULL,
    detail text DEFAULT ''::text NOT NULL,
    first_seen timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT code_update_kind_check CHECK ((kind = ANY (ARRAY['git'::text, 'offer'::text, 'npm'::text, 'pip'::text, 'audit'::text, 'error'::text])))
);


--
