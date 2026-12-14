-- Name: claude_usage id; Type: DEFAULT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.claude_usage ALTER COLUMN id SET DEFAULT nextval('board.claude_usage_id_seq'::regclass);


--
