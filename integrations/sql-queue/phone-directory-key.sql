-- #43: read-key hash for scoped WhatsApp directory. No phone permissions are changed.
alter table public.doinglio_core_installations
  add column if not exists phone_read_key_hash text check (phone_read_key_hash is null or phone_read_key_hash ~ '^[0-9a-f]{64}$');
