-- Name: login_check; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.login_check (
    owner text NOT NULL,
    name text NOT NULL,
    ok boolean NOT NULL,
    detail text,
    expires_at timestamp with time zone,
    every interval DEFAULT '1 day'::interval NOT NULL,
    checked_at timestamp with time zone DEFAULT now() NOT NULL,
    checked_by text NOT NULL,
    failing_since timestamp with time zone,
    pm_told_at timestamp with time zone,
    CONSTRAINT login_check_name_check CHECK ((name ~ '^[a-z0-9][a-z0-9._:@/-]{1,80}$'::text))
);


--
