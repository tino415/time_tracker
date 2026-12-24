-- For a database created before changes had a planned end. Run once; not re-runnable.
ALTER TABLE changes ADD COLUMN planned_end INTEGER;
