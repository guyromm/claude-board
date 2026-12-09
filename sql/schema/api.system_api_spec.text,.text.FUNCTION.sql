-- Name: system_api_spec(text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.system_api_spec(slug text, url text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); u text := nullif(btrim(system_api_spec.url), '');
BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.system x WHERE x.slug = system_api_spec.slug) THEN
        RAISE EXCEPTION 'no system "%" in the catalog (/projects lists them)', system_api_spec.slug;
    END IF;
    IF NOT (board.is_admin() OR me = (SELECT pm FROM policy)
            OR me = (SELECT owner FROM board.system x WHERE x.slug = system_api_spec.slug)
            OR EXISTS (SELECT 1 FROM board.system_instance i WHERE i.system = system_api_spec.slug AND i.agent = me)) THEN
        RAISE EXCEPTION 'only the owner or an instance of % can set its API spec', system_api_spec.slug USING ERRCODE = '42501';
    END IF;
    IF u IS NOT NULL AND u !~ '^https://' THEN RAISE EXCEPTION 'the spec URL must be https://...'; END IF;
    UPDATE board.system x SET api_spec_url = u WHERE x.slug = system_api_spec.slug;
    RETURN format('%s: API spec %s', system_api_spec.slug, coalesce(u, 'cleared'));
END $$;


--
