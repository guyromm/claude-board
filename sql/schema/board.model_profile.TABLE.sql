-- Name: model_profile; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.model_profile (
    name text NOT NULL,
    canon text,
    description text DEFAULT ''::text NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by text,
    CONSTRAINT model_profile_canon_check CHECK (((canon IS NULL) OR (canon ~ '^claude-[a-z0-9-]+$'::text))),
    CONSTRAINT model_profile_name_check CHECK ((name ~ '^[a-z][a-z0-9-]{0,30}$'::text))
);


--
