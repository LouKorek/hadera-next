# Hadera Next

The management system of Hapoel Hadera FC. Sister of Tony Next: React + TypeScript + Vite, Supabase (Postgres, Auth, RLS,
Edge Functions), deployed on Netlify. Hebrew, right to left; every text the user sees lives in `src/i18n`.

- `src/` – the web app
- `supabase/migrations/` – database schema and access rules, applied in order; each is tested locally first (`supabase/tests/local`)
- `scripts/check-direction.mjs` – fails the build on a physical direction class (left/right) in the screens
- `scripts/docs/build.py` – builds the designed page of the architecture document

Code only: no data, documents or secrets of the club are kept in this repository.
