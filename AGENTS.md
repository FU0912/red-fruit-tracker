# Media data integrity

- `RelatedScreenshotAttachment.data` stores the exact bytes supplied by the selected file or photo representation. Never resize, transcode, recompress, strip metadata, or replace those bytes.
- Keep thumbnails and playback previews in separate derived fields such as `previewData`. Derived media must never replace the original payload used for export, Photos saving, backup, or restore.
- Preserve original filenames, media types, ordering, and both resources of Live Photos. Preserve video and animated-image bytes as supplied.
- Performance and storage changes may optimize loading, display decoding, and caching. Never add automatic media or backup compression, background recompression, or a migration that rewrites source bytes. Any explicitly requested container optimization must pass byte-for-byte restore checks.
- Any change to media import, persistence, export, backup, restore, or migration must include a byte-for-byte round-trip check for representative image and paired-media payloads.
