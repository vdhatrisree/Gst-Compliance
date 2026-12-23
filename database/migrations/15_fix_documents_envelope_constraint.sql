-- Migration 15 - Update gst_document_envelope_v1 to allow Phase 4 plain PDFs
-- and Phase 13 AES-256-GCM+BSW07 CP-ABE encrypted documents alongside AES-256-GCM-v1.
begin;

alter table public.documents drop constraint if exists gst_document_envelope_v1;

alter table public.documents
    add constraint gst_document_envelope_v1
    check (
        -- 1. Synthetic / metadata-only row without an uploaded file
        (
            storage_path is null
            and encryption_scheme is null
            and wrapped_dek is null
            and ciphertext_hash is null
        )
        or
        -- 2. Phase 4 unencrypted PDF upload
        (
            storage_path is not null
            and encryption_scheme is null
            and wrapped_dek is null
            and ciphertext_hash is null
            and file_hash ~ '^[a-f0-9]{64}$'
            and file_size between 1 and 20971520
            and mime_type = 'application/pdf'
        )
        or
        -- 3. Phase 13 CP-ABE encrypted upload (AES-256-GCM+BSW07 or AES-256-GCM-v1)
        (
            storage_path is not null
            and encryption_scheme in ('AES-256-GCM+BSW07', 'AES-256-GCM-v1')
            and key_epoch > 0
            and jsonb_typeof(wrapped_dek) = 'object'
            and file_hash ~ '^[a-f0-9]{64}$'
            and ciphertext_hash ~ '^[a-f0-9]{64}$'
            and file_size between 1 and 20971520
            and mime_type = 'application/octet-stream'
        )
    );

commit;

