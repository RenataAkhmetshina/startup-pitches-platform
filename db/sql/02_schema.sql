-- items table, created by admin so app_rw never needs CREATE

\connect pitches
SET ROLE admin;

CREATE TABLE IF NOT EXISTS items (
    id              SERIAL PRIMARY KEY,
    title           VARCHAR(200) NOT NULL,      -- startup name / pitch title
    description     TEXT,                       -- the pitch itself
    created_at      TIMESTAMP WITHOUT TIME ZONE,
    attachment_key  VARCHAR(300),               -- S3 key of the pitch deck
    attachment_name VARCHAR(200),
    attachment_type VARCHAR(100)
);

-- default privileges apply to new tables; grant explicitly too in case they changed
GRANT SELECT, INSERT, UPDATE, DELETE ON items TO app_rw;
GRANT USAGE, SELECT ON SEQUENCE items_id_seq TO app_rw;
GRANT SELECT ON items TO app_ro;

RESET ROLE;
