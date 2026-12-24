-- Name: summary_save_check(text, text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.summary_save_check(me text, slug text) RETURNS void
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE asked timestamptz; n integer; live boolean := slug = 'chat-summary-' || me;
BEGIN
    IF NOT live AND slug !~ ('^chat-summary-' || me || '-(\d{4}-\d{2}-\d{2}|\d{4}-w\d{2})$') THEN RETURN; END IF;
    SELECT a.summary_prompted_at INTO asked FROM agent a WHERE a.handle = me AND coalesce(a.summary_prompted_slug, 'chat-summary-' || me) = summary_save_check.slug;
    IF NOT live THEN
        SELECT greatest(asked, max(m.created_at)) INTO asked FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = me
          JOIN agent h ON h.handle = m.sender AND h.kind = 'human'
         WHERE strpos(m.body, 'board doc save ' || slug || ' ') > 0;
    END IF;
    SELECT count(*) INTO n FROM (
        SELECT v.saved_at AS at FROM doc_version v JOIN doc d ON d.id = v.doc_id WHERE d.slug = summary_save_check.slug
        UNION ALL SELECT d.updated_at FROM doc d WHERE d.slug = summary_save_check.slug) x WHERE x.at > asked;
    IF asked IS NULL OR n >= 2 THEN
        RAISE EXCEPTION 'not saved: % is only updated when it is due or guy asks (guy 12-24: too many versions, wasted tokens). %',
            slug, CASE WHEN live THEN 'Wait for the "[board] your chat summary is due" line. If guy asked you for it in your chat, ask guy to press "now" on https://board.webgma.co.il/summaries'
                       ELSE 'Wait for a "[board] your chat summary is due" line that names it; guy requests a day or a week with the round arrow on https://board.webgma.co.il/summaries' END;
    END IF;
END $_$;


--
