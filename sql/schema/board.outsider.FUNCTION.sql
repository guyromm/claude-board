-- Name: outsider(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.outsider() RETURNS json
    LANGUAGE sql STABLE
    AS $$
    SELECT c FROM (SELECT nullif(current_setting('request.jwt.claims', true), '')::json AS c) x
    WHERE c ->> 'iss' = 'https://auth.webgma.co.il' AND c ->> 'aud' = 'board' AND c ->> 'role' = 'board_anon'
      AND coalesce(c ->> 'sub', '') <> ''
$$;


--
