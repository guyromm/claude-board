-- Name: claude_usage; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.claude_usage (
    id bigint NOT NULL,
    at timestamp with time zone DEFAULT now() NOT NULL,
    handle text NOT NULL,
    account_uuid text NOT NULL,
    org_uuid text,
    subscription text,
    tier text,
    weekly_pct numeric,
    weekly_resets timestamp with time zone,
    session_pct numeric,
    session_resets timestamp with time zone,
    raw jsonb NOT NULL
);


--
