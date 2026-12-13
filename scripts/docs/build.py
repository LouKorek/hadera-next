# Hadera Next. Builds the designed page of the architecture document from the Markdown source.
# The same builder as Tony Next's scripts/docs/build.py, with the club's logo and colours.
# Use: python3 scripts/docs/build.py <source.md> <out.html> [logo.svg]
# The source starts with: a title line, one status paragraph holding "מצב עדכני: D.M.YYYY",
# a bullet list of addresses, then a line of three dashes. Needs: pip install markdown
import re, html, markdown, pathlib, sys

if len(sys.argv) < 3: sys.exit(__doc__ or 'Use: build.py <source.md> <out.html> [logo.svg]')
here = pathlib.Path(__file__).resolve().parents[2]
src = pathlib.Path(sys.argv[1]).read_text(encoding='utf8')
logo = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else here / 'public/brand/hadera-logo.svg').read_text(encoding='utf8')
logo = logo.replace('<svg ', '<svg class="logo" role="img" aria-label="הפועל חדרה" ', 1)

# head matter: title line, status paragraph, the bullet list of addresses
m = re.match(r'# ([^\n]+)\n\n([^\n]+)\n\n((?:- [^\n]+\n)+)\n---\n', src)
title, lead, facts = m.group(1), m.group(2), m.group(3)
body_md = src[m.end():]
facts = [f[2:] for f in facts.strip().split('\n')]
scale = facts.pop()  # the "היקף היום" line becomes the number strip
nums = re.findall(r'(?:כ‑)?([\d,]+) ([^·]+?)(?: ·|$)', scale.split(':', 1)[1])

STATUS = {'✅': ('ok', 'קיים'), '🔶': ('part', 'חלקי'), '⬜': ('plan', 'מתוכנן')}
def chips(s):
    for k, (c, t) in STATUS.items():
        s = s.replace(k, f'<span class="st st-{c}" title="{t}"><i></i>{t}</span>')
    return s

md = markdown.Markdown(extensions=['tables', 'sane_lists'])
def inline(s):
    md.reset(); h = md.convert(s)
    return re.sub(r'^<p>|</p>$', '', h.strip())

sections, toc = [], []
for part in re.split(r'\n---\n', body_md):
    part = part.strip()
    if not part: continue
    h = re.match(r'## (\d+)\. (.+?)\n', part)
    num, name = h.group(1), h.group(2)
    st = next((k for k in STATUS if k in name), None)
    name = re.sub('|'.join(STATUS), '', name).strip()
    md.reset(); body = md.convert(part[h.end():])
    body = re.sub(r'<table>', '<div class="tbl"><table>', body).replace('</table>', '</table></div>')
    body = re.sub(r'<h3>(\d+\.\d+) ', r'<h3><b class="n">\1</b> ', body)
    body = chips(body)
    body = body.replace('<code>', '<code dir="ltr">')
    body = re.sub(r'<a href="(https?://[^"]+)"', r'<a target="_blank" rel="noopener" href="\1"', body)
    sid = f's{num}'
    chip = chips(st) if st else ''
    sections.append(f'<section id="{sid}"><header><span class="num">{int(num):02d}</span><h2>{html.escape(name)}</h2>{chip}</header>{body}</section>')
    toc.append(f'<li><a href="#{sid}"><b>{int(num):02d}</b><span>{html.escape(name.split(" – ")[0])}</span></a></li>')

def linkify(s):
    s = html.escape(s)
    s = re.sub(r'(https://\S+)', r'<a dir="ltr" target="_blank" rel="noopener" href="\1">\1</a>', s)
    s = re.sub(r'`([^`]+)`', r'<code dir="ltr">\1</code>', s)
    s = re.sub(r'(github\.com/\S+)', r'<span dir="ltr">\1</span>', s)
    return s

lead_html = re.sub(r'(</span>)\s*(?:קיים|חלקי|מתוכנן)', r'\1', chips(inline(lead)))
# the date in the header is the document's own "current as of" date, so it cannot go stale
_m = re.search(r'מצב עדכני: (\d{1,2})\.(\d{1,2})\.(\d{4})', src)
stamp = (f"{int(_m.group(1))} {['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'][int(_m.group(2)) - 1]} {_m.group(3)}" if _m else '')
page = f'''<!DOCTYPE html>
<html lang="he" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Hadera Next Architecture</title>
<meta name="claude:search" content="מסמך הארכיטקטורה המאוחד של Hadera Next, מערכת הניהול של מועדון הכדורגל הפועל חדרה: טכנולוגיה, מודל נתונים, הרשאות, ניהול חוזים, סנכרון והחלטות. עמוד קריאה בעברית מימין לשמאל עם תוכן עניינים, בצבעי המועדון.">
<meta name="claude:viewport-fit-sides" content="cover">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Heebo:wght@400;500;700;800&family=Rubik:wght@500;600;700&display=swap">
<style>
/* Layout: a dark band in the club's colours on top (as the app's sidebar), then a sticky contents rail beside one reading column. */
:root {{
  --paper: #f5f3f1; --card: #ffffff; --line: #e6e2de; --line-2: #cbc6c1; --text: #16181a; --muted: #5f5b57; --faint: #8f8a85;
  --ink: #16181a; --ink-2: #1f2224; --on-ink: #f5f3f1; --on-ink-muted: #b4b0ac;
  --neon: #ff8286; --red: #d71920; --mark: #fde3e4; --royal: #8e1218; --link: #a3131a;
  --ok: #006144; --ok-soft: #dff0e8; --part: #8a5a00; --part-soft: #fdf3dc; --plan: #5d625f; --plan-soft: #e9ebe8;
  --code-bg: #e9ebe8;
  --he: "Heebo", "Arial Hebrew", "Segoe UI", system-ui, sans-serif;
  --lat: "Rubik", "Heebo", ui-sans-serif, system-ui, sans-serif;
  --mono: ui-monospace, "SF Mono", "Cascadia Mono", Menlo, Consolas, monospace;
}}
@media (prefers-color-scheme: dark) {{ :root:not([data-theme="light"]) {{
  --paper: #0e100f; --card: #171a18; --line: #262a28; --line-2: #3a403d; --text: #f1f3f0; --muted: #a3a9a5; --faint: #6b716d;
  --ink-2: #1f2224; --mark: #4a1114; --link: #ff8286;
  --ok: #7fd6b3; --ok-soft: #0f2a21; --part: #f0c060; --part-soft: #2e2408; --plan: #a3a9a5; --plan-soft: #1f2321;
  --code-bg: #1f2321; color-scheme: dark }} }}
:root[data-theme="dark"] {{
  --paper: #0e100f; --card: #171a18; --line: #262a28; --line-2: #3a403d; --text: #f1f3f0; --muted: #a3a9a5; --faint: #6b716d;
  --ink-2: #1f2224; --mark: #4a1114; --link: #ff8286;
  --ok: #7fd6b3; --ok-soft: #0f2a21; --part: #f0c060; --part-soft: #2e2408; --plan: #a3a9a5; --plan-soft: #1f2321;
  --code-bg: #1f2321; color-scheme: dark }}
* {{ box-sizing: border-box }}
body {{ background: var(--paper); color: var(--text); font: 400 16px/1.7 var(--he); margin: 0 }}
.wrap {{ max-width: 1180px; margin: 0 auto; padding-left: max(16px, env(safe-area-inset-left, 0px)); padding-right: max(16px, env(safe-area-inset-right, 0px)) }}
a {{ color: var(--link); text-underline-offset: 3px }}
a:focus-visible, summary:focus-visible {{ outline: 2px solid var(--red); outline-offset: 2px; border-radius: 4px }}
code {{ font: 500 .86em/1.4 var(--mono); background: var(--code-bg); padding: .08em .38em; border-radius: 4px; unicode-bidi: isolate; overflow-wrap: anywhere }}

/* the band */
.band {{ background: var(--ink); color: var(--on-ink); margin-top: calc(-1 * env(safe-area-inset-top, 0px)); padding-top: calc(env(safe-area-inset-top, 0px) + 2.25rem); padding-bottom: 2rem; position: relative; overflow: hidden }}
.band::after {{ content: ""; position: absolute; inset-block: 0; inset-inline-end: -40px; width: 180px; transform: skewX(-18deg);
  background: repeating-linear-gradient(90deg, var(--red) 0 10px, #ffffff 10px 20px, transparent 20px 44px); opacity: .92 }}
.band .wrap {{ position: relative; z-index: 1; display: flex; flex-direction: column; gap: 1.1rem }}
.logo {{ height: 76px; width: 76px; align-self: flex-start; background: #fff; border-radius: 50%; padding: 3px }}
.eyebrow {{ font: 700 .78rem/1 var(--lat); letter-spacing: .22em; color: var(--neon); text-transform: uppercase; direction: ltr; text-align: right }}
h1 {{ font: 800 clamp(1.7rem, 4.2vw, 2.7rem)/1.15 var(--he); margin: 0; text-wrap: balance; max-width: 22ch }}
.lead {{ color: var(--on-ink-muted); max-width: 68ch; margin: 0; font-size: .98rem }}
.lead strong {{ color: var(--on-ink) }}
.band .st {{ background: #1e1e1e; color: var(--on-ink); border-color: #333 }}
.band .st i {{ background: #7fd6b3 }} .band .st-part i {{ background: #f0c060 }} .band .st-plan i {{ background: transparent; border: 1.5px solid #a8a8a8 }}
.facts {{ list-style: none; margin: 0; padding: 0; display: flex; flex-wrap: wrap; gap: .35rem 1.5rem; font-size: .88rem; color: var(--on-ink-muted) }}
.facts a {{ color: var(--on-ink) }} .facts code {{ background: #1e1e1e; color: var(--on-ink) }}
.nums {{ display: flex; flex-wrap: wrap; gap: 0; margin: .4rem 0 0; padding: 0; list-style: none; border-top: 1px solid #2a2a2a }}
.nums li {{ flex: 1 1 130px; padding: .9rem 0 0; padding-inline-end: 1rem; position: relative }}
.nums li::before {{ content: ""; position: absolute; inset-block-start: -1px; inset-inline-start: 0; width: 28px; height: 3px; background: var(--red) }}
.nums b {{ display: block; font: 700 1.9rem/1 var(--lat); font-variant-numeric: tabular-nums; color: #fff; direction: ltr; text-align: right }}
.nums span {{ font-size: .8rem; color: var(--on-ink-muted) }}

/* contents + column */
.grid {{ display: grid; grid-template-columns: 250px minmax(0, 1fr); gap: 3rem; padding-block: 2.5rem 4rem; align-items: start }}
nav {{ position: sticky; top: calc(env(safe-area-inset-top, 0px) + 1rem); max-height: calc(100vh - 2rem); overflow: auto; font-size: .9rem }}
nav summary {{ font: 700 .72rem/1 var(--lat); letter-spacing: .2em; color: var(--muted); text-transform: uppercase; cursor: pointer; list-style: none; padding: .3rem 0 .8rem; direction: ltr; text-align: right }}
nav summary::-webkit-details-marker {{ display: none }}
nav ol {{ list-style: none; margin: 0; padding: 0; border-inline-start: 1px solid var(--line) }}
nav a {{ display: flex; gap: .7rem; align-items: baseline; padding: .32rem .9rem; color: var(--muted); text-decoration: none; border-inline-start: 2px solid transparent; margin-inline-start: -1px; line-height: 1.35 }}
nav a b {{ font: 600 .82rem/1 var(--lat); color: var(--faint); font-variant-numeric: tabular-nums; min-width: 1.4em }}
nav a:hover, nav a.on {{ color: var(--text); border-inline-start-color: var(--text) }}
nav a.on b {{ color: var(--text) }}
main {{ min-width: 0; display: flex; flex-direction: column; gap: 3.2rem }}
section {{ scroll-margin-top: 1rem; min-width: 0 }}
section > header {{ display: flex; flex-wrap: wrap; align-items: baseline; gap: .5rem .9rem; padding-bottom: .7rem; border-bottom: 2px solid var(--text); margin-bottom: 1.1rem }}
.num {{ font: 700 1.05rem/1 var(--lat); background: var(--red); color: #fff; padding: .32em .5em .26em; border-radius: 3px; font-variant-numeric: tabular-nums; align-self: center }}
h2 {{ font: 800 1.5rem/1.25 var(--he); margin: 0; text-wrap: balance; flex: 1 1 12ch }}
h3 {{ font: 700 1.12rem/1.35 var(--he); margin: 2rem 0 .5rem; text-wrap: balance }}
h3 .n {{ font: 700 .95em/1 var(--lat); color: var(--muted); margin-inline-end: .35em }}
section p, section li {{ max-width: 74ch }}
/* running text is set flush to both edges from tablet width up; the last line of each paragraph stays at the start side.
   On a narrow phone it stays aligned to the start: with code names in the line, stretching leaves wide holes. */
@media (min-width: 600px) {{ section p, section li, .lead {{ text-align: justify; text-justify: inter-word; text-align-last: start }} }}
section p {{ margin: .7rem 0 }}
section ul, section ol {{ padding-inline-start: 1.25rem; margin: .6rem 0; display: flex; flex-direction: column; gap: .32rem }}
section li::marker {{ color: var(--faint) }}
strong {{ font-weight: 700 }}

/* status */
.st {{ display: inline-flex; align-items: center; gap: .4em; font: 500 .74rem/1 var(--he); padding: .34em .65em; border-radius: 99px; border: 1px solid transparent; white-space: nowrap; vertical-align: .12em; margin-inline: .15em }}
.st i {{ width: .58em; height: .58em; border-radius: 50%; flex: none }}
.st-ok {{ background: var(--ok-soft); color: var(--ok) }} .st-ok i {{ background: var(--ok) }}
.st-part {{ background: var(--part-soft); color: var(--part) }} .st-part i {{ background: var(--part) }}
.st-plan {{ background: var(--plan-soft); color: var(--plan) }} .st-plan i {{ border: 1.5px solid var(--plan) }}

/* tables */
.tbl {{ overflow-x: auto; margin: 1rem 0; border: 1px solid var(--line); border-radius: 8px; background: var(--card) }}
table {{ border-collapse: collapse; width: 100%; font-size: .9rem; line-height: 1.55 }}
th {{ text-align: start; font: 700 .76rem/1.3 var(--he); color: var(--muted); padding: .7rem .9rem; border-bottom: 1px solid var(--line-2); white-space: nowrap; background: var(--card) }}
td {{ padding: .65rem .9rem; border-bottom: 1px solid var(--line); vertical-align: top; min-width: 9ch }}
tr:last-child td {{ border-bottom: 0 }}
td:first-child {{ font-weight: 700; min-width: 13ch }}
footer {{ border-top: 1px solid var(--line); padding-block: 1.5rem 2.5rem; color: var(--muted); font-size: .82rem; display: flex; flex-wrap: wrap; gap: .4rem 1.5rem; justify-content: space-between }}
footer span[dir=ltr] {{ font: 600 .8rem/1.6 var(--lat); letter-spacing: .14em; text-transform: uppercase }}

@media (max-width: 860px) {{
  .grid {{ grid-template-columns: minmax(0, 1fr); gap: 1.5rem; padding-block: 1.25rem 3rem }}
  nav {{ position: static; max-height: none; background: var(--card); border: 1px solid var(--line); border-radius: 8px; padding: .7rem .9rem .3rem }}
  nav summary {{ padding-bottom: .5rem }}
  nav ol {{ columns: 2; column-gap: 1rem; border: 0; padding-bottom: .5rem }}
  nav a {{ padding: .28rem 0; border: 0; margin: 0; break-inside: avoid }}
  .band::after {{ width: 64px; inset-inline-end: -30px; opacity: .28 }}
  h2 {{ font-size: 1.3rem }}
}}
@media (prefers-reduced-motion: no-preference) {{ html {{ scroll-behavior: smooth }} }}
</style></head><body>
<div dir="rtl" lang="he">
<div class="band"><div class="wrap">
  {logo}
  <div class="eyebrow">System architecture · {stamp}</div>
  <h1>{html.escape(title.split(' · ', 1)[1])}</h1>
  <p class="lead">{lead_html}</p>
  <ul class="facts">{''.join(f'<li>{linkify(f)}</li>' for f in facts)}</ul>
  <ul class="nums">{''.join(f'<li><b>{n}</b><span>{html.escape(l.strip())}</span></li>' for n, l in nums)}</ul>
</div></div>
<div class="wrap grid">
  <nav aria-label="תוכן העניינים"><details id="toc" open><summary>Contents</summary><ol>{''.join(toc)}</ol></details></nav>
  <main>{''.join(sections)}</main>
</div>
<div class="wrap"><footer><span>Hadera Next · מסמך הארכיטקטורה המאוחד · המקור: <code dir="ltr">claude/hadera-next-architecture.md</code> בפרויקט</span><span>הפועל חדרה</span></footer></div>
</div>
<script>
(function () {{
  var toc = document.getElementById('toc');
  var narrow = window.matchMedia('(max-width: 860px)');
  function fit() {{ toc.open = !narrow.matches }}
  fit(); narrow.addEventListener('change', fit);
  var links = [].slice.call(document.querySelectorAll('nav a'));
  var byId = {{}}; links.forEach(function (a) {{ byId[a.getAttribute('href').slice(1)] = a }});
  if (!('IntersectionObserver' in window)) return;
  var io = new IntersectionObserver(function (es) {{
    es.forEach(function (e) {{ if (e.isIntersecting) {{ links.forEach(function (a) {{ a.classList.remove('on') }}); var a = byId[e.target.id]; if (a) a.classList.add('on') }} }})
  }}, {{ rootMargin: '-10% 0px -75% 0px' }});
  document.querySelectorAll('main section').forEach(function (s) {{ io.observe(s) }});
  links.forEach(function (a) {{ a.addEventListener('click', function () {{ if (narrow.matches) toc.open = false }}) }});
}})();
</script>
</body></html>
'''
out = pathlib.Path(sys.argv[2])
out.write_text(page, encoding='utf8')
print(len(page), 'bytes;', len(sections), 'sections; numbers:', nums)
