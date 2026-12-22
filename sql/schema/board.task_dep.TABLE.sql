-- Name: task_dep; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.task_dep (
    task_id bigint NOT NULL,
    depends_on bigint NOT NULL,
    created_by text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT task_dep_check CHECK ((task_id <> depends_on))
);


--
