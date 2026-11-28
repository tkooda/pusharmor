-- Raises the stored name cap (src/db/sql.ts NAME_JSON_MAX) from 6000 to 56000 chars, so a row
-- holds name entries for 49 other devices at the largest entry the Worker accepts: one entry is
-- "<40-char id>":"<1024-char entry>" (1069 chars), 49 entries with commas and braces are 52431.
-- Only the trigger is replaced; no row is read or written. The pending and rm caps are unchanged.
DROP TRIGGER peers_json_cap;
CREATE TRIGGER peers_json_cap BEFORE UPDATE OF name, pending, rm ON peers
WHEN (length(NEW.name) > 56000 AND length(NEW.name) > length(OLD.name))
  OR (length(NEW.pending) > 16000 AND length(NEW.pending) > length(OLD.pending))
  OR (length(NEW.rm) > 32000 AND length(NEW.rm) > length(OLD.rm))
BEGIN
  SELECT RAISE(ABORT, 'pa-json-cap');
END;
