# Nutribox Osoblje

Aplikacija za Nutribox kuhinju: čekiranje (QR + GPS), raspored, godišnji i bolovanje, dokumenta (sanitarna, ugovor, lični dokument), prijem robe, otpis, realni proizvodni nalog, slanje radnih sati knjigovođi i agenciji.

- `index.html` — cela aplikacija (jedna stranica, radi na telefonu, može da se doda na početni ekran)
- `config.js` — adresa Supabase projekta `nutribox-osoblje` i javni ključ
- `supabase/01_osnova.sql` — baza (pokreće se u Supabase → SQL Editor)
- `apps-script/Code.gs` — slanje mejlova (Google Apps Script)

Uloge: kuvar · šef kuhinje · administrator. Prvi registrovani nalog je administrator; ostale odobrava administrator u tabu Tim → Nalozi.
