ALTER TABLE sources ADD COLUMN display_name TEXT CHECK (display_name IS NULL OR length(trim(display_name)) > 0);
ALTER TABLE source_album_organization ADD COLUMN display_name TEXT
    CHECK (display_name IS NULL OR length(trim(display_name)) > 0);

PRAGMA user_version = 7;
