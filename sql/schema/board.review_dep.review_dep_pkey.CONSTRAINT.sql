-- Name: review_dep review_dep_pkey; Type: CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.review_dep
    ADD CONSTRAINT review_dep_pkey PRIMARY KEY (review_id, depends_on);


--
