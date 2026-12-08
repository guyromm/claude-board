-- Name: review_prereview_version; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.review_prereview_version (
    grp text NOT NULL,
    version integer NOT NULL,
    summary text,
    items jsonb NOT NULL,
    through timestamp with time zone,
    saved_at timestamp with time zone NOT NULL,
    saved_by text
);


--
