-- Name: guest_message guest_message_pkey; Type: CONSTRAINT; Schema: board; Owner: -
--

ALTER TABLE ONLY board.guest_message
    ADD CONSTRAINT guest_message_pkey PRIMARY KEY (handle, message_id);


--
