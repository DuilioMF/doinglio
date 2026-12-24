-- Explicit subscriber/company binding. Existing administrator link is unchanged.
CREATE TABLE IF NOT EXISTS public.doinglio_phone_installation_access (
  phone_e164 text NOT NULL,
  specialist_key text NOT NULL,
  installation_id uuid NOT NULL REFERENCES public.doinglio_core_installations(installation_id) ON DELETE CASCADE,
  database_name text NOT NULL CHECK (length(trim(database_name)) BETWEEN 1 AND 120),
  linked_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (phone_e164,specialist_key),
  FOREIGN KEY (phone_e164,specialist_key) REFERENCES public.doinglio_phone_access(phone_e164,specialist_key) ON DELETE CASCADE
);
ALTER TABLE public.doinglio_phone_installation_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.doinglio_phone_installation_access FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.doinglio_phone_installation_access TO service_role;
