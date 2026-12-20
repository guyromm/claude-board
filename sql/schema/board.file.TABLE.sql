-- Name: file; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.file (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    mime text DEFAULT 'application/octet-stream'::text NOT NULL,
    bytes bytea NOT NULL,
    size bigint,
    sha256 text,
    note text,
    shared_with text[] DEFAULT '{}'::text[] NOT NULL,
    uploaded_by text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    sealed_at timestamp with time zone,
    CONSTRAINT file_name_check CHECK (((length(name) >= 1) AND (length(name) <= 200)))
);

ALTER TABLE ONLY board.file FORCE ROW LEVEL SECURITY;


--
