-- Optional extension of schema 7. Rebuildable image metadata and user edits have separate lifetimes.
CREATE TABLE IF NOT EXISTS photo_index (
    media_id INTEGER PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,
    metadata TEXT,
    corrections TEXT
);
SELECT media_id, metadata, corrections FROM photo_index LIMIT 0;

-- A scan row also records successful detection with no faces. No pixels are stored.
CREATE TABLE IF NOT EXISTS photo_face_scans (
    media_id INTEGER PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,
    stamp TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS photo_people (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL DEFAULT '',
    curated INTEGER NOT NULL DEFAULT 0 CHECK (curated IN (0, 1))
);
CREATE TABLE IF NOT EXISTS photo_faces (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    media_id INTEGER NOT NULL REFERENCES photo_face_scans(media_id) ON DELETE CASCADE,
    person_id INTEGER NOT NULL REFERENCES photo_people(id),
    bounds TEXT NOT NULL,
    feature BLOB NOT NULL,
    UNIQUE (person_id, media_id)
);
CREATE INDEX IF NOT EXISTS photo_faces_media ON photo_faces(media_id);
CREATE TRIGGER IF NOT EXISTS forget_empty_person AFTER DELETE ON photo_faces
BEGIN
    DELETE FROM photo_people WHERE id = OLD.person_id
        AND NOT EXISTS (SELECT 1 FROM photo_faces WHERE person_id = OLD.person_id);
END;
SELECT s.stamp, p.name, p.curated, f.bounds, f.feature FROM photo_face_scans s
JOIN photo_faces f ON f.media_id = s.media_id JOIN photo_people p ON p.id = f.person_id LIMIT 0;

-- Restore only from a local, verified copy of the same photo. Never included in portable JSON.
CREATE TABLE IF NOT EXISTS photo_originals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    media_id INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
    version TEXT NOT NULL UNIQUE,
    before_hash TEXT NOT NULL,
    after_hash TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS photo_originals_media ON photo_originals(media_id, id);
SELECT media_id, version, before_hash, after_hash FROM photo_originals LIMIT 0;

-- A dismissal is local to this workspace and this exact set of catalog media IDs.
CREATE TABLE IF NOT EXISTS photo_hidden_recommendations (
    result_key TEXT PRIMARY KEY,
    dimension TEXT NOT NULL,
    name TEXT NOT NULL,
    member_count INTEGER NOT NULL
);
SELECT result_key, dimension, name, member_count FROM photo_hidden_recommendations LIMIT 0;
