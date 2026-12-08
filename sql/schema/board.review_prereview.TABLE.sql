-- Name: review_prereview; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.review_prereview (
    grp text NOT NULL,
    summary text,
    items jsonb DEFAULT '{}'::jsonb NOT NULL,
    through timestamp with time zone,
    saved_at timestamp with time zone,
    saved_by text,
    prompted_at timestamp with time zone,
    prompted_mark timestamp with time zone
);


--
