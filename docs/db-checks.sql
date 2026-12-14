-- Run locally on the primary via Session Manager as postgres. Expect four errors.
SELECT pg_is_in_recovery();
SELECT application_name,state,sync_state,replay_lsn FROM pg_stat_replication;
BEGIN;
SET LOCAL ROLE app_ro;
INSERT INTO items(title) VALUES ('should fail');
ROLLBACK;
BEGIN;
SET LOCAL ROLE app_rw;
CREATE TABLE forbidden(id int);
ROLLBACK;
BEGIN;
DO $$ BEGIN EXECUTE format('CREATE ROLE policy_probe LOGIN PASSWORD %L', 'A1!' || repeat('b',10)); END $$;
ROLLBACK;
BEGIN;
DO $$ BEGIN EXECUTE format('CREATE ROLE policy_probe LOGIN PASSWORD %L', 'A1' || repeat('b',12)); END $$;
ROLLBACK;
