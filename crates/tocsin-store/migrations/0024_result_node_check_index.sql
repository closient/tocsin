-- SPDX-License-Identifier: AGPL-3.0-only
--
-- Migration 24: one node's results of one check, the question a restart and
-- `/api/v1/federation/nodes` ask for every configured check. With only
-- `(node_id, started_at)` and `(check_id, started_at)` to choose from, a
-- node with no row for a check read every row it had, once per such check
-- (and the per-check index reads every row of a check only another node
-- runs). `health` lets the walk back to the last `up` result stay in the
-- index.
CREATE INDEX check_result_by_node_check
    ON check_result (node_id, check_id, started_at, health);
