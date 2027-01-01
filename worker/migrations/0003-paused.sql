-- For a database created before a change could be paused. Run once; not re-runnable.
ALTER TABLE changes ADD COLUMN paused INTEGER;
