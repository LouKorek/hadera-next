# The bench: every screen in four sizes

`bash scripts/bench/run.sh` builds the app, serves it, and opens every live screen at 360, 390, 820 and 1366 pixels wide,
signed in as an owner, with **invented** players and users (the names and numbers in `scan.py`; no database, no real data).

It fails when a page is wider than the screen, when the console shows an error, when a phone tap target is under 40px,
when the page is not right to left, or when a screen is empty. Pictures are saved in `/tmp/hn-bench/<screen>-<size>.png`:
look at them before a screen goes up.

A new screen: add its address to `SCREENS` and whatever it reads to `TABLES` / `RPC`.
`shim.sql` is the other half of the bench: the parts of Supabase the migrations lean on, for the local database tests
(`supabase/tests/local`).
