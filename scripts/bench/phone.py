"""What a phone does that a window of its size does not: a finger, the notch, the keyboard, a guided tour over a frozen header.

run-phone.sh builds and serves the app and calls this file; the database's answers are scan.py's invented data.
A phone here is an emulation (Chrome with touch, a phone's pixel ratio and address bar, and the safe-area insets
of a phone with a notch); it is not Safari on an iPhone. It fails on:
  tour      a step whose target is hidden (behind the tour's card, behind the frozen header, or off the screen)
  touch     a table that a finger cannot scroll both ways, or whose header / totals / names leave while it scrolls
  notch     anything of the app drawn under the notch or under the home bar
  keyboard  the assistant's box or its Send button out of view once the keyboard took the lower part of the screen
Pictures land in $BENCH_OUT/phone (default /tmp/hn-bench/phone).
"""
import asyncio, json, os, re, sys
sys.path.insert(0, os.path.dirname(__file__))
import scan  # noqa: E402  (reads sys.argv[1] as the address)
from playwright.async_api import async_playwright

BASE = scan.BASE
OUT = os.path.join(scan.OUT, 'phone')
UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1'
# name, width, height, pixel ratio, notch (top inset), home bar (bottom inset)
PHONES = [('iphone', 390, 844, 3, 59, 34), ('small', 360, 640, 2, 24, 0)]
TOURS = [('payments', '/payments'), ('contracts', '/contracts'), ('review', '/review'), ('players', '/players'), ('liabilities', '/liabilities'),
         ('deadlines', '/deadlines'), ('documents', '/documents'), ('users', '/users'), ('assistant', f'/assistant?thread={scan.T1}'), ('reports', '/reports'), ('sync', '/sync')]

STEP = """() => {
  const dlg = document.querySelector('[role=dialog][aria-modal=true]'); if (!dlg) return null
  const ring = dlg.querySelector('.ring-2'), card = dlg.querySelector('.rounded-xl.bg-card')
  const R = e => { if (!e) return null; const r = e.getBoundingClientRect(); return { top: r.top, bottom: r.bottom, left: r.left, right: r.right, h: r.height, w: r.width } }
  const head = [...document.querySelectorAll('.app-top, [data-page-head], header')].filter(e => { const s = getComputedStyle(e); return s.position === 'sticky' || s.position === 'fixed' })
  const headBottom = Math.max(0, ...head.map(e => { const r = e.getBoundingClientRect(); return r.top <= 1 ? r.bottom : 0 }))
  const title = dlg.querySelector('.text-xl')?.innerText, count = dlg.querySelector('.label-caps')?.innerText
  return { ring: R(ring), card: R(card), headBottom, vh: innerHeight, vw: innerWidth, title, count, last: !![...dlg.querySelectorAll('button')].find(b => b.innerText.trim() === 'סיימתי') }
}"""

async def tour(pg, name, label, bad):
    """Opens the screen's tour from its "?" and walks it: every step's target has to be in view, clear of the card."""
    helps = pg.locator('button[aria-label="סיור מודרך במסך"]')
    n = await helps.count(); opened = False
    for i in range(n):
        if await helps.nth(i).is_visible(): await helps.nth(i).tap(); opened = True; break
    if not opened: bad.append(f'{name} {label}: no "?" in view'); return
    for k in range(12):
        await pg.wait_for_timeout(650)
        s = await pg.evaluate(STEP)
        if not s: break
        why = None
        if s['ring']:
            r, c = s['ring'], s['card']
            top, bottom = max(r['top'], 0), min(r['bottom'], c['top'] if c['top'] > s['vh'] / 2 else s['vh'])
            if c['top'] <= s['vh'] / 2: top = max(top, c['bottom'])          # a card above the target
            seen = bottom - top
            need = min(r['h'], 56)
            if seen < need - 1: why = f"target hidden (only {seen:.0f}px of {r['h']:.0f} in view; card at {c['top']:.0f}-{c['bottom']:.0f})"
            elif r['left'] < -9 or r['right'] > s['vw'] + 9: why = 'target off the side'
        if c := s['card']:
            if c['bottom'] > s['vh'] + 1 or c['top'] < 0 or c['left'] < 0 or c['right'] > s['vw'] + 1: why = (why or '') + ' card off the screen'
        await pg.screenshot(path=f'{OUT}/tour-{name}-{label}-{k + 1}.png')
        print(('FAIL' if why else 'ok  '), f'tour {name:12}{label:8}', s['count'], '·', s['title'], ('· ' + why) if why else '')
        if why: bad.append(f'tour {name} {label} step {k + 1}: {why}')
        nxt = pg.locator('[role=dialog][aria-modal=true] button', has_text=re.compile('^(הבא|סיימתי)')).first
        await nxt.tap()
        if s['last']: break
    await pg.wait_for_timeout(300)
    if await pg.locator('[role=dialog][aria-modal=true]').count(): bad.append(f'tour {name} {label}: did not close')

FRAME = """() => {
  const f = [...document.querySelectorAll('[role=region][tabindex]')].filter(e => e.scrollWidth > e.clientWidth + 4 || e.scrollHeight > e.clientHeight + 4).sort((a, b) => b.scrollWidth - a.scrollWidth)[0]
  if (!f) return null
  const fr = f.getBoundingClientRect(), th = f.querySelector('thead th, thead td'), first = f.querySelector('tbody tr td, tbody tr th'), tot = f.querySelector('[data-total], tfoot')
  const R = e => { if (!e) return null; const r = e.getBoundingClientRect(); return { top: r.top - fr.top, bottom: fr.bottom - r.bottom, start: fr.right - r.right } }
  const top = Math.max(fr.top, ...[...document.querySelectorAll('.app-top, .page-head, thead')].map(e => { const r = e.getBoundingClientRect(); return r.bottom < innerHeight / 2 ? r.bottom : 0 })) + 8
  const bot = Math.min(fr.bottom, innerHeight) - 90
  return { x: Math.min(Math.max(fr.left + fr.width / 2, 20), innerWidth - 20), y: Math.max(top + 10, Math.min((top + bot) / 2, innerHeight - 100)), sl: f.scrollLeft, st: f.scrollTop, sw: f.scrollWidth, cw: f.clientWidth, sh: f.scrollHeight, ch: f.clientHeight, th: R(th), first: R(first), tot: R(tot),
           page: (document.scrollingElement || document.documentElement).scrollTop, main: document.querySelector('.app-main')?.scrollTop || 0, inView: fr.top >= -1 && fr.bottom <= innerHeight + 1 }
}"""

async def swipe(cdp, x, y, dx=0, dy=0):
    """A finger put down, dragged and lifted: real touch events through the browser's input pipeline."""
    pt = lambda i: [{'x': round(x + dx * i / 12), 'y': round(y + dy * i / 12), 'id': 1}]
    await cdp.send('Input.dispatchTouchEvent', {'type': 'touchStart', 'touchPoints': pt(0)})
    for i in range(1, 13):
        await cdp.send('Input.dispatchTouchEvent', {'type': 'touchMove', 'touchPoints': pt(i)}); await asyncio.sleep(0.016)
    await cdp.send('Input.dispatchTouchEvent', {'type': 'touchEnd', 'touchPoints': []})

async def touch(pg, cdp, name, label, bad):
    """A finger on the widest table: up and down inside it, then sideways, wherever it stands; the header, the names and the totals stay."""
    a = await pg.evaluate(FRAME)
    if not a: print('ok  ', f'touch {name:12}{label:8}', 'no table wider or longer than its frame here'); return
    await pg.evaluate("() => document.querySelector('[role=region][tabindex]')?.scrollIntoView({ block: 'center' })"); await pg.wait_for_timeout(250)
    a = await pg.evaluate(FRAME); notes = []
    await swipe(cdp, a['x'], a['y'], dy=-260); await pg.wait_for_timeout(350)
    b = await pg.evaluate(FRAME)
    if b['st'] <= a['st'] + 20 and b['page'] <= a['page'] + 20 and b['main'] <= a['main'] + 20: notes.append(f"a finger on the table scrolls nothing down (table {a['st']}→{b['st']}, page {a['page']}→{b['page']})")
    if a['sw'] > a['cw'] + 4:
        before = await pg.evaluate(FRAME)
        await swipe(cdp, before['x'], before['y'], dx=240); await pg.wait_for_timeout(350)       # rtl: content moves with the finger
        c = await pg.evaluate(FRAME)
        if abs(c['sl'] - before['sl']) < 20:
            await swipe(cdp, before['x'], before['y'], dx=-240); await pg.wait_for_timeout(350); c = await pg.evaluate(FRAME)
        if abs(c['sl'] - before['sl']) < 20: notes.append(f"a finger does not scroll the table sideways ({before['sl']}→{c['sl']})")
        if abs(c['st'] - before['st']) > 30 or abs(c['page'] - before['page']) > 30: notes.append('a sideways swipe also moved the screen up or down')
    else: c = b
    if c['th'] and abs(c['th']['top']) > 2: notes.append(f"header row left its place ({c['th']['top']:.0f}px)")
    if c['first'] and abs(c['first']['start']) > 2 and c['sw'] > c['cw'] + 4: notes.append(f"names column left its place ({c['first']['start']:.0f}px)")
    if c['tot'] and c['tot']['bottom'] < -2: notes.append('totals row out of the frame')
    await pg.screenshot(path=f'{OUT}/touch-{name}-{label}.png')
    print(('FAIL' if notes else 'ok  '), f'touch {name:12}{label:8}', f"down: table {a['st']}→{b['st']}, page {a['page']}→{b['page']}; sideways: {a['sl']}→{c['sl']}", '; '.join(notes))
    bad += [f'touch {name} {label}: {x}' for x in notes]

NOTCH = """([top, bottom]) => {
  const vh = innerHeight, out = []
  const seen = e => { const s = getComputedStyle(e); return s.visibility !== 'hidden' && s.display !== 'none' && +s.opacity > 0 }
  for (const e of document.querySelectorAll('button, a[href], input, select, textarea, h1, [data-total], [role=status]')) {
    if (!seen(e)) continue
    const r = e.getBoundingClientRect(); if (!r.width || !r.height) continue
    let fixed = false; for (let p = e; p && p !== document.body; p = p.parentElement) { const cs = getComputedStyle(p); if (cs.position === 'fixed' || (cs.position === 'sticky' && (cs.top !== 'auto' || cs.bottom !== 'auto'))) { fixed = true; break } }
    if (!fixed) continue                                       // what scrolls with the page passes under the notch and comes back
    if (r.right < 1 || r.left > innerWidth - 1) continue        // a closed drawer waits off the side
    if (r.top < top - 1 && r.bottom > 1) out.push('under the notch: ' + (e.getAttribute('aria-label') || e.innerText || e.tagName).slice(0, 30) + ' @' + Math.round(r.top))
    if (r.bottom > vh - bottom + 1 && r.top < vh - 1) out.push('under the home bar: ' + (e.getAttribute('aria-label') || e.innerText || e.tagName).slice(0, 30))
  }
  return [...new Set(out)].slice(0, 6)
}"""

async def notch(pg, name, label, top, bottom, bad, tag=''):
    if not top and not bottom: return
    out = await pg.evaluate(NOTCH, [top, bottom])
    await pg.screenshot(path=f'{OUT}/notch-{name}-{label}{tag}.png')
    print(('FAIL' if out else 'ok  '), f'notch {name:12}{label:8}{tag}', '; '.join(out))
    bad += [f'notch {name} {label}{tag}: {x}' for x in out]

async def keyboard(b, name, w, h, dpr, bad):
    """The assistant with the keyboard up. A phone's keyboard takes about 40% of the height; the page that is left (the
    way Chrome on Android resizes it) has to keep the box, its Send button and the end of the conversation in view."""
    for path, tag in ((f'/assistant?thread={scan.T1}', 'thread'), ('/assistant', 'empty')):
        ctx = await context(b, w, h, dpr)
        pg = await ctx.new_page(); scan.BENCH['variant'] = 'on'
        await pg.goto(BASE + path); await pg.wait_for_timeout(900)
        box = pg.locator('form[data-tour="ai-input"] textarea').first
        await box.tap(); await pg.wait_for_timeout(150)
        await pg.set_viewport_size({'width': w, 'height': h - round(h * .4)}); await pg.wait_for_timeout(450)
        await box.type('מה ההתחייבות שלנו לעונה?')
        m = await pg.evaluate("""() => { const f = document.querySelector('form[data-tour="ai-input"]'), t = f.querySelector('textarea'), s = f.querySelector('button[type=submit]') || f.querySelector('button')
          const R = e => { const r = e.getBoundingClientRect(); return { top: r.top, bottom: r.bottom } }
          const top = Math.max(0, ...[...document.querySelectorAll('.app-top')].map(e => e.getBoundingClientRect().bottom))
          return { vh: innerHeight, t: R(t), s: R(s), top, focused: document.activeElement === t, room: R(f).top - top } }""")
        notes = []
        if not m['focused']: notes.append('the box lost the focus')
        if m['t']['top'] < m['top'] - 1 or m['t']['bottom'] > m['vh'] + 1: notes.append(f"the box is out of view ({m['t']['top']:.0f}-{m['t']['bottom']:.0f} of {m['vh']})")
        if m['s']['top'] < m['top'] - 1 or m['s']['bottom'] > m['vh'] + 1: notes.append('the Send button is out of view')
        if m['room'] < 90: notes.append(f"only {m['room']:.0f}px of the conversation left above the box")
        await pg.screenshot(path=f'{OUT}/keyboard-{tag}-{name}.png')
        print(('FAIL' if notes else 'ok  '), f'keyboard {tag:9}{name:8}', f"{m['room']:.0f}px of the conversation above the box", '; '.join(notes))
        bad += [f'keyboard {tag} {name}: {x}' for x in notes]
        await ctx.close()

async def context(b, w, h, dpr):
    ctx = await b.new_context(viewport={'width': w, 'height': h}, device_scale_factor=dpr, is_mobile=True, has_touch=True, user_agent=UA, service_workers='block', locale='he-IL')
    await ctx.route(re.compile(r'.*/(rest|auth|functions)/v1/.*'), scan.answer)
    await ctx.add_init_script(f"for (const k of ['sb-127-auth-token','sb-localhost-auth-token']) localStorage.setItem(k, {json.dumps(json.dumps(scan.SESSION))})")
    return ctx

async def main():
    os.makedirs(OUT, exist_ok=True)
    only = sys.argv[2].split(',') if len(sys.argv) > 2 else None
    bad = []
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
        for label, w, h, dpr, top, bottom in PHONES:
            ctx = await context(b, w, h, dpr)
            for name, path in TOURS:
                if only and name not in only: continue
                pg = await ctx.new_page(); errs = []
                pg.on('pageerror', lambda e, errs=errs: errs.append(str(e)))
                cdp = await ctx.new_cdp_session(pg)
                if top or bottom:
                    try: await cdp.send('Emulation.setSafeAreaInsetsOverride', {'insets': {'top': top, 'bottom': bottom, 'left': 0, 'right': 0}})
                    except Exception as e: print('note: this Chrome cannot set the notch:', str(e)[:80]); top = bottom = 0
                scan.BENCH['variant'] = 'on'
                await pg.goto(BASE + path); await pg.wait_for_timeout(900)
                await notch(pg, name, label, top, bottom, bad)
                await touch(pg, cdp, name, label, bad)
                await pg.evaluate("() => { scrollTo(0, 600); document.querySelector('.app-main')?.scrollTo?.(0, 600) }"); await pg.wait_for_timeout(250)
                await notch(pg, name, label, top, bottom, bad, '-scrolled')
                await pg.evaluate("() => { scrollTo(0, 0); document.querySelector('.app-main')?.scrollTo?.(0, 0) }"); await pg.wait_for_timeout(150)
                await tour(pg, name, label, bad)
                if errs: bad.append(f'{name} {label}: {errs[:2]}'); print('FAIL', name, label, errs[:2])
                await pg.close()
            await ctx.close()
            if not only or 'assistant' in only: await keyboard(b, label, w, h, dpr, bad)
        await b.close()
    print('\n' + (f'{len(bad)} problems:\n  ' + '\n  '.join(bad) if bad else 'phone: all in order'))
    sys.exit(1 if bad else 0)

if __name__ == '__main__':
    asyncio.run(main())
