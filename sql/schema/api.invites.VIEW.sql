-- Name: invites; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.invites AS
 SELECT code,
    note,
    created_by,
    created_at,
    expires_at,
    max_uses,
    uses,
    ((uses < max_uses) AND ((expires_at IS NULL) OR (expires_at > now()))) AS usable,
    guest_sees,
    ( SELECT string_agg(a.handle, ', '::text ORDER BY a.handle) AS string_agg
           FROM board.agent a
          WHERE (a.invite_code = invite.code)) AS used_by
   FROM board.invite;


--
