-- Name: share; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.share (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    email text NOT NULL,
    sub text,
    file_id uuid,
    doc_id bigint,
    doc_version integer,
    shared_by text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    revoked_at timestamp with time zone,
    revoked_by text,
    last_opened_at timestamp with time zone,
    opens integer DEFAULT 0 NOT NULL,
    CONSTRAINT share_check CHECK (((file_id IS NULL) <> (doc_id IS NULL))),
    CONSTRAINT share_check1 CHECK (((doc_id IS NULL) = (doc_version IS NULL))),
    CONSTRAINT share_email_check CHECK (((email = lower(email)) AND (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'::text) AND (length(email) < 255)))
);


--
