-- The one table that events-api needs. Every pod in both clusters shares it.
CREATE TABLE events (
    -- The caller chooses this ID, so sending the same event twice cannot store it twice.
    event_id            uuid PRIMARY KEY,
    event_type          text NOT NULL,
    symbol              text,
    payload             jsonb NOT NULL,
    -- Both are empty when no symbol was given or quotes-api could not answer.
    quote_price         numeric(12, 2),
    quote_as_of         timestamptz,
    received_by_cluster text NOT NULL,
    received_at         timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX events_by_time ON events (received_at DESC, event_id);
CREATE INDEX events_by_type_and_time ON events (event_type, received_at DESC, event_id);
