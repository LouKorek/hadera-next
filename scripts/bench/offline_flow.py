"""The offline flow end to end, in a real browser, with the bench's invented data (no database):
open the payments and review screens online; the network goes; the screens still open on what they showed, with the
line that says from when; a payment and a review decision are recorded and wait in the queue (shown in the shell);
the network returns; each is sent exactly once, in order, with the id it was given when it was queued.
Run: bash scripts/bench/run-offline.sh   (builds and serves like run.sh)"""
import asyncio, json, re, sys
sys.argv = sys.argv[:2]
import scan
from playwright.async_api import async_playwright

BASE = sys.argv[1] if len(sys.argv) > 1 else 'http://127.0.0.1:4179'
fails = 0
def ok(name, cond):
    global fails
    print('PASS' if cond else 'FAIL', name)
    if not cond: fails += 1

async def main():
    sent = []   # every apply_once the database received: (id, fn)
    async def answer(route):
        req = route.request
        if req.url.endswith('/rest/v1/rpc/apply_once'):
            b = json.loads(req.post_data or '{}'); sent.append((b.get('p_id'), b.get('p_fn'), b.get('p_args')))
            # the same id twice would be "repeat": count it, the database would apply it once
            return await route.fulfill(status=200, content_type='application/json', body=json.dumps({'id': b.get('p_id'), 'status': 'applied', 'result': None}))
        return await scan.answer(route)
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
        ctx = await b.new_context(viewport={'width': 1366, 'height': 900}, service_workers='block', locale='he-IL')
        await ctx.route(re.compile(r'.*/(rest|auth|functions)/v1/.*'), answer)
        await ctx.add_init_script(f"for (const k of ['sb-127-auth-token','sb-localhost-auth-token']) localStorage.setItem(k, {json.dumps(json.dumps(scan.SESSION))})")
        pg = await ctx.new_page()
        go = lambda path: pg.evaluate(f"history.pushState({{}}, '', '{path}'); dispatchEvent(new PopStateEvent('popstate'))")
        await pg.goto(BASE + '/payments'); await pg.wait_for_timeout(1200)
        await go('/review'); await pg.wait_for_timeout(1000)
        await go('/payments'); await pg.wait_for_timeout(800)

        await ctx.set_offline(True)
        await go('/review'); await pg.wait_for_timeout(600)
        body = await pg.inner_text('body')
        ok('offline: the review list still opens on what it showed', 'לבדיקה' in body and scan.REVIEW[0]['player_name'] in body)
        ok('offline: the banner and the line that says the data is kept', 'אין חיבור לרשת' in body and 'מוצג מידע שמור מ' in body)
        # a review decision without network
        card = pg.locator('div.flex.flex-col.p-4', has_text=scan.REVIEW[8]['player_name']).filter(has_text='חתום').first
        await card.get_by_role('button', name='טופל', exact=True).click()
        await pg.get_by_role('dialog').get_by_role('button', name='אישור').click(); await pg.wait_for_timeout(500)
        body = await pg.inner_text('body')
        ok('the decision waits: the shell counts it, the card says so', '1 ממתינות לשליחה' in body and 'החלטה ממתינה לשליחה' in body)

        await go('/payments'); await pg.wait_for_timeout(600)
        await pg.locator('main button.transition-shadow').first.click(); await pg.wait_for_timeout(300)
        dlg = pg.get_by_role('dialog')
        await dlg.locator('input[type=number]').fill('321')
        await dlg.get_by_role('button', name='רישום תשלום').click(); await pg.wait_for_timeout(500)
        body = await pg.inner_text('body')
        ok('a payment without network waits, and the window says so', 'נשמר במכשיר' in body and '2 ממתינות לשליחה' in body)
        await pg.keyboard.press('Escape'); await pg.wait_for_timeout(300)
        ok('nothing was sent while there was no network', sent == [])
        # the list of waiting writes
        await pg.get_by_role('button', name=re.compile('ממתינות לשליחה')).click(); await pg.wait_for_timeout(300)
        lst = await pg.get_by_role('dialog').last.inner_text()
        ok('the list shows what and when, in order', 'טופל:' in lst and '321' in lst and lst.index('טופל:') < lst.index('321') and 'נשמר ב' in lst)
        if 'טופל:' not in lst or '321' not in lst: print(lst)
        await pg.keyboard.press('Escape'); await pg.wait_for_timeout(300)

        queued = await pg.evaluate("""() => new Promise(res => { const r = indexedDB.open('hadera-next'); r.onsuccess = () => {
          const q = r.result.transaction('outbox').objectStore('outbox').getAll(); q.onsuccess = () => res(q.result.map(i => [i.id, i.fn])) } })""")
        ok('each waiting write already carries its own id', len(queued) == 2 and all(re.fullmatch(r'[0-9a-f-]{36}', i) for i, _ in queued))

        await ctx.set_offline(False)
        await pg.evaluate("dispatchEvent(new Event('online'))"); await pg.wait_for_timeout(1500)
        ids = [x[0] for x in sent]
        ok('the network returns: both are sent, the decision first, then the payment', [x[1] for x in sent] == ['review_decide', 'payment_add'])
        ok('each exactly once, with the id it was given when queued', sorted(ids) == sorted(i for i, _ in queued) and len(set(ids)) == 2)
        ok('the payment carries its sum in agorot; the decision asks that the finding still be open', sent[1][2]['p_amount_agorot'] == 32100 and sent[0][2]['p_expect_status'] == 'open')
        body = await pg.inner_text('body')
        ok('the queue is empty and the banner is gone', 'ממתינות לשליחה' not in body and 'אין חיבור לרשת' not in body)
        await pg.evaluate("dispatchEvent(new Event('online'))"); await pg.wait_for_timeout(800)
        ok('a second "online" sends nothing again', len(sent) == 2)
        await b.close()
    print('offline flow:', 'ok' if not fails else f'{fails} failed'); sys.exit(1 if fails else 0)

asyncio.run(main())
