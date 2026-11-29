-- 1
SELECT id, path, layout, available FROM sources LIMIT 0;
SELECT id, source_id, relative_path, kind, available FROM media LIMIT 0;
SELECT id, name FROM albums LIMIT 0;
SELECT album_id, media_id, position FROM album_media LIMIT 0;
-- 2
SELECT id, source_id, old_path, new_path, is_directory, file_identity FROM pending_rename LIMIT 0;
-- 3
SELECT id, source_id, album_path, favorite, rating_half FROM source_album_organization LIMIT 0;
SELECT id, name, normalized_name FROM tags LIMIT 0;
SELECT source_album_id, tag_id FROM source_album_tags LIMIT 0;
SELECT source_album_id, media_id, position FROM source_album_cover_media LIMIT 0;
-- 4
SELECT video_id, structure FROM video_works LIMIT 0;
SELECT video_id, media_id, role, set_position, position FROM video_work_images LIMIT 0;
-- 5
SELECT entity, last_id FROM catalog_identity_sequence LIMIT 0;
-- 7
SELECT display_name FROM sources LIMIT 0;
SELECT display_name FROM source_album_organization LIMIT 0;
