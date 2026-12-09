-- Name: files; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.files AS
 SELECT id,
    name,
    mime,
    size,
    sha256,
    note,
    shared_with,
    uploaded_by,
    created_at
   FROM board.file f
  WHERE board.file_visible(f.*);


--
