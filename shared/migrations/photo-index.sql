-- Optional extension of schema 7. Rebuildable image metadata and user edits have separate lifetimes.
CREATE TABLE IF NOT EXISTS photo_index (
    media_id INTEGER PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,
    metadata TEXT,
    corrections TEXT
);
SELECT media_id, metadata, corrections FROM photo_index LIMIT 0;
