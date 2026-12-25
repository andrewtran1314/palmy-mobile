-- Private shares: a 6-digit PIN gates the public page. NULL pin = public.
-- Stored plaintext on purpose — the owner reads it back in the app to hand
-- to recipients; treat it as a room key, not a credential.
ALTER TABLE shares ADD COLUMN pin TEXT;
