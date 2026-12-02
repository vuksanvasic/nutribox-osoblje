// Podešavanja Supabase projekta (nutribox-osoblje).
// Javni (publishable) ključ je javan po dizajnu — podatke štiti zaštita u bazi (RLS), ne ovaj ključ.
// NIKADA ovde ne stavljati tajni (secret / service_role) ključ.
window.APP_CONFIG = {
  SUPABASE_URL: "https://tcknujlxnqjvkmdbvfkk.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_mopPD0hdSICijWnsAe0FXA_sHKr0VoX"
};
