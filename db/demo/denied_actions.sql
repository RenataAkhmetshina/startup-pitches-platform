-- run by hand on the primary, not at bootstrap

-- as app_rw:
CREATE TABLE hacker (id int);            -- ERROR: permission denied for schema public
DROP TABLE items;                         -- ERROR: must be owner of table items
-- as app_ro:
INSERT INTO items (title) VALUES ('x');   -- ERROR: permission denied for table items
-- weak password rejected by credcheck (as postgres or admin):
ALTER ROLE app_ro PASSWORD 'Short1!';     -- ERROR: password length should be ... at least 13
ALTER ROLE app_ro PASSWORD 'Abcdefgh12345'; -- ERROR: password must contain at least 1 special character
