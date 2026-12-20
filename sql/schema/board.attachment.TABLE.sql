-- Name: attachment; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.attachment (
    id bigint NOT NULL,
    file_id uuid NOT NULL,
    message_id bigint,
    doc_id bigint,
    attached_by text NOT NULL,
    attached_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT attachment_check CHECK (((message_id IS NULL) <> (doc_id IS NULL)))
);

ALTER TABLE ONLY board.attachment FORCE ROW LEVEL SECURITY;


--
