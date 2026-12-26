-- Name: notify_changed(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.notify_changed() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    PERFORM pg_notify('board_changed', TG_TABLE_NAME);
    RETURN NULL;
END $$;


--
