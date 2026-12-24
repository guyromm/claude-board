-- Name: review_fact; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.review_fact (
    review_id bigint NOT NULL,
    rev integer NOT NULL,
    files text[] DEFAULT '{}'::text[] NOT NULL,
    facts text[] DEFAULT '{}'::text[] NOT NULL,
    risk text NOT NULL,
    superseded_by bigint[] DEFAULT '{}'::bigint[] NOT NULL,
    superseded_share numeric,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    missing_at text[] DEFAULT '{}'::text[] NOT NULL,
    CONSTRAINT review_fact_risk_check CHECK ((risk = ANY (ARRAY['high'::text, 'medium'::text, 'low'::text])))
);


--
