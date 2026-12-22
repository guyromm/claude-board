-- Name: autotune; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.autotune AS
 SELECT autotune,
    tune_h,
    round(((1)::numeric / tune_h), 2) AS nudge_mult,
    round(tune_h, 2) AS compact_mult,
    tune_gap,
    tune_at,
    tune_note,
    idle_nudge_every,
    board.tuned_every(idle_nudge_every) AS nudge_every_eff,
    pm_sweep_every,
    board.tuned_every(pm_sweep_every) AS sweep_every_eff,
    auto_compact_k,
    board.tuned_compact_k() AS compact_k_eff
   FROM board.policy p;


--
