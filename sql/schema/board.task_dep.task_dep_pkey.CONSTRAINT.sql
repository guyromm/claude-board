-- Name: task_dep task_dep_pkey; Type: CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.task_dep
    ADD CONSTRAINT task_dep_pkey PRIMARY KEY (task_id, depends_on);


--
