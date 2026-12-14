-- Name: claude_usage_push(text, text, text, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.claude_usage_push(account text, data text, org text DEFAULT NULL::text, subscription text DEFAULT NULL::text, tier text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_me(); j jsonb;
BEGIN
    IF coalesce(account, '') !~ '^[0-9a-fA-F-]{8,64}$' THEN RETURN 'error: account must be the login''s account uuid'; END IF;
    BEGIN j := data::jsonb; EXCEPTION WHEN others THEN RETURN 'error: data is not JSON'; END;
    IF jsonb_typeof(j) <> 'object' THEN RETURN 'error: data is not a JSON object'; END IF;
    INSERT INTO board.claude_usage (handle, account_uuid, org_uuid, subscription, tier, weekly_pct, weekly_resets,
                                    session_pct, session_resets, raw)
    VALUES (me, lower(account), nullif(left(org, 64), ''), nullif(left(subscription, 40), ''), nullif(left(tier, 80), ''),
            coalesce(j #>> '{seven_day,utilization_precise}', j #>> '{seven_day,utilization}')::numeric,
            (j #>> '{seven_day,resets_at}')::timestamptz,
            coalesce(j #>> '{five_hour,utilization_precise}', j #>> '{five_hour,utilization}')::numeric,
            (j #>> '{five_hour,resets_at}')::timestamptz,
            jsonb_strip_nulls(jsonb_build_object('seven_day', j -> 'seven_day', 'five_hour', j -> 'five_hour',
                                                 'limits', j -> 'limits', 'extra_usage', j -> 'extra_usage')));
    RETURN 'ok';
END $_$;


--
