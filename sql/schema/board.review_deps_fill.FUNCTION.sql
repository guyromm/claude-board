-- Name: review_deps_fill(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_deps_fill() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    INSERT INTO board.review_dep (review_id, depends_on)
    SELECT DISTINCT NEW.id, m.g[1]::bigint
    FROM regexp_matches(NEW.title || E'\n' || coalesce(NEW.description, ''), '!(\d{1,6})(?![\d])', 'g') m(g)
    WHERE m.g[1]::bigint < NEW.id AND EXISTS (SELECT 1 FROM board.review x WHERE x.id = m.g[1]::bigint)
    ON CONFLICT DO NOTHING;
    RETURN NULL;
END $$;


--
