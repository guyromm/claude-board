-- Name: review_dep; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.review_dep (
    review_id bigint NOT NULL,
    depends_on bigint NOT NULL,
    CONSTRAINT review_dep_check CHECK ((review_id <> depends_on))
);


--
