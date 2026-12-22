-- Name: model_off_canon(text, text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.model_off_canon(m text, canon text) RETURNS boolean
    LANGUAGE sql IMMUTABLE
    AS $_$
    SELECT canon IS NOT NULL AND m IS NOT NULL AND regexp_replace(m, '\[1m\]$', '') <> canon
$_$;


--
