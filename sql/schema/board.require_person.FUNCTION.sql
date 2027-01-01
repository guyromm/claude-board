-- Name: require_person(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.require_person() RETURNS text
    LANGUAGE plpgsql STABLE
    AS $$
BEGIN
    IF NOT board.via_auth() THEN RAISE EXCEPTION 'only a signed-in person can share with someone outside' USING ERRCODE = '42501'; END IF;
    RETURN board.me();
END $$;


--
