-- Name: attachments; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.attachments AS
 SELECT a.id,
    a.file_id,
    f.name,
    f.mime,
    f.size,
    a.message_id,
    d.slug AS doc_slug,
    a.attached_by,
    a.attached_at
   FROM ((board.attachment a
     JOIN board.file f ON ((f.id = a.file_id)))
     LEFT JOIN board.doc d ON ((d.id = a.doc_id)))
  WHERE (f.sealed_at IS NOT NULL);


--
