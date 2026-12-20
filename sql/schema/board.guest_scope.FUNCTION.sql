-- Name: guest_scope(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.guest_scope() RETURNS text[]
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT g.sees FROM board.guest g,
           (SELECT nullif(current_setting('request.jwt.claims', true), '')::json AS c) x
    WHERE x.c ->> 'iss' IS DISTINCT FROM 'https://auth.webgma.co.il' AND g.handle = x.c ->> 'handle'
$$;


--
