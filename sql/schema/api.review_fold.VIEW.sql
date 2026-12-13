-- Name: review_fold; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.review_fold AS
 SELECT unnest(review_fold) AS pattern
   FROM board.policy;


--
