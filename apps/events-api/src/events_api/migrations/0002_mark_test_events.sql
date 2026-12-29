-- Marks events that were sent by the regression test, so that customers never see them.
-- The default lets the previous version keep adding events while a release is in progress.
ALTER TABLE events ADD COLUMN is_test boolean NOT NULL DEFAULT false;
