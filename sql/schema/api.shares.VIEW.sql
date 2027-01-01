-- Name: shares; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.shares AS
 SELECT s.id,
    s.email,
    s.file_id,
    d.slug AS doc,
    s.doc_version,
    d.version AS doc_now,
    COALESCE(f.name, d.title) AS title,
    s.shared_by,
    s.created_at,
    s.revoked_at,
    s.revoked_by,
    s.last_opened_at,
    s.opens,
    (s.sub IS NOT NULL) AS signed_in
   FROM ((board.share s
     LEFT JOIN board.file f ON ((f.id = s.file_id)))
     LEFT JOIN board.doc d ON ((d.id = s.doc_id)))
  WHERE board.is_admin();


--
