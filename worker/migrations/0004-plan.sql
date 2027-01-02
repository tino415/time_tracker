-- For a database created before the plan. Run once; not re-runnable.
CREATE TABLE records (account_id TEXT NOT NULL, sync_id TEXT NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL, version INTEGER NOT NULL, deleted_at INTEGER, seq INTEGER NOT NULL, PRIMARY KEY (account_id, sync_id));
CREATE INDEX records_seq ON records (account_id, seq);
ALTER TABLE changes ADD COLUMN plan_line_id TEXT;
