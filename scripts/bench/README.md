# The bench: every screen in four sizes

`bash scripts/bench/run.sh` builds the app, serves it, and opens every live screen at 360, 390, 820 and 1366 pixels wide,
signed in as an owner, with **invented** players and users (the names and numbers in `scan.py`; no database, no real data).

It fails when a page is wider than the screen, when the console shows an error, when a phone tap target is under 40px,
when the page is not right to left, or when a screen is empty. Pictures are saved in `/tmp/hn-bench/<screen>-<size>.png`:
look at them before a screen goes up.

A new screen: add its address to `SCREENS` and whatever it reads to `TABLES` / `RPC`.
`shim.sql` is the other half of the bench: the parts of Supabase the migrations lean on, for the local database tests
(`supabase/tests/local`).

What stays in view: the screens in `SCROLLED` (scan.py) are taken a second time at phone and desktop size after
scrolling: the page to its end, the widest table frame to its middle and sideways to its far end. That picture is
`<screen>-<size>-scrolled.png` (the window only), and it fails when the title is not in view, when a phone's frozen
header is taller than 17% of the window (plus the filter line), when the table's header row, its first column or (where
the screen has one) its totals row left the window, when the frame's sideways scrollbar is below the window, or when
something covers the offline banner. The pay table has a line for every player of the squad (46), so the screens scroll.

## What only a phone does

`bash scripts/bench/run-phone.sh [screen,screen]` (pictures in `/tmp/hn-bench/phone`) checks, on two phones (one with a
notch and a home bar), what a window of a phone's size does not show: a finger scrolling every wide table down and
sideways with its header, names and totals in place; nothing of the app under the notch or the home bar; the
assistant's box and Send button in view with the keyboard up; and every step of every screen's guided tour in view,
clear of the tour's card and of the frozen header. It is Chrome emulating a phone, not Safari on an iPhone.

## The files a report hands out

`bash scripts/bench/run-reports.sh [report,report]` saves every report's Excel file and PDF as a person gets them
(`/tmp/hn-bench/reports`), from the invented data. The PDF is printed the way a print window with "background
graphics" off prints it. Look at them before a change to `src/lib/reportXlsx.ts` or `src/lib/reportPdf.ts` goes up.
