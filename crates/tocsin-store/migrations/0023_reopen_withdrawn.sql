-- SPDX-License-Identifier: AGPL-3.0-only
--
-- Migration 23: an outage still ends once, except that an end this hub
-- wrote by withdrawing it can be taken back. A node pinned to the store a
-- newer one replaced (`keep_store`, docs/design/federation.md, "Duplicate
-- node ids") gets back the outages that replacement withdrew, open as they
-- were, so their real ends arrive from the kept store at the seqs it
-- numbered them with. Only the end is cleared, all three columns of it;
-- nothing else of the outage changes.
--
-- `node_store.kept_at` marks the store a node keeps, from when it was
-- first kept: every other store of that node is refused as retired, never
-- read as a second machine, so a stray push can't conflict the node again.
-- It is cleared once the configuration no longer keeps that store.
ALTER TABLE node_store ADD COLUMN kept_at INTEGER;

DROP TRIGGER outage_only_ends;

CREATE TRIGGER outage_only_ends
BEFORE UPDATE ON outage
WHEN NEW.id IS NOT OLD.id
    OR NEW.node_id IS NOT OLD.node_id
    OR NEW.subject_kind IS NOT OLD.subject_kind
    OR NEW.check_id IS NOT OLD.check_id
    OR NEW.component_id IS NOT OLD.component_id
    OR NEW.health IS NOT OLD.health
    OR NEW.started_at IS NOT OLD.started_at
    OR NEW.alerted IS NOT OLD.alerted
    OR NEW.origin_store IS NOT OLD.origin_store
    OR NEW.origin_id IS NOT OLD.origin_id
    OR NEW.opened_seq IS NOT OLD.opened_seq
    OR (
        NOT (
            OLD.ending = 'withdrawn'
            AND NEW.ended_at IS NULL
            AND NEW.ending IS NULL
            AND NEW.ended_seq IS NULL
        )
        AND (
            OLD.ended_at IS NOT NULL
            OR NEW.ended_at IS NULL
            OR NEW.ending IS NULL
            OR NEW.ended_seq IS NULL
        )
    )
BEGIN
    SELECT RAISE(ABORT, 'an outage can only have ended_at and ending set, once, with ended_seq, or a withdrawn end cleared');
END;
