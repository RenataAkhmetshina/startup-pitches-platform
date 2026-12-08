-- Roles for the pitches DB. Run once by postgres.sh on the primary.
-- Passwords come from SSM via environment variables (\getenv), not from this file.

\getenv admin_pw ADMIN_PW
\getenv rw_pw RW_PW
\getenv ro_pw RO_PW
\getenv repl_pw REPL_PW

SET password_encryption = 'scram-sha-256';

-- admin: owns tables, not used by the app
CREATE ROLE admin LOGIN CREATEROLE PASSWORD :'admin_pw';
-- app_rw: the app, DML only
CREATE ROLE app_rw LOGIN CONNECTION LIMIT 50 PASSWORD :'rw_pw';
-- app_ro: read-only
CREATE ROLE app_ro LOGIN CONNECTION LIMIT 10 PASSWORD :'ro_pw';
-- replicator: streaming replication only
CREATE ROLE replicator LOGIN REPLICATION CONNECTION LIMIT 5 PASSWORD :'repl_pw';

CREATE DATABASE pitches OWNER admin;

-- slot keeps WAL until the replica receives it
SELECT pg_create_physical_replication_slot('replica_1');

\connect pitches

REVOKE ALL ON DATABASE pitches FROM PUBLIC;
GRANT CONNECT ON DATABASE pitches TO app_rw, app_ro;

ALTER SCHEMA public OWNER TO admin;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO app_rw, app_ro;
-- note: no CREATE on the schema for app_rw / app_ro

-- every table admin creates later is automatically usable by the app roles
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin IN SCHEMA public
  GRANT SELECT ON TABLES TO app_ro;
