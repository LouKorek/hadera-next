"""The files a report hands out, as a person gets them: every report's Excel file and PDF, from invented data.

run.sh's server has to be up (this file is called by run-reports.sh). For each report it presses "Excel" and keeps the
file, presses "PDF" and prints the page the app sends to the printer, and saves both in $BENCH_OUT/reports.
"""
import asyncio, json, os, re, sys
sys.path.insert(0, os.path.dirname(__file__))
import scan  # noqa: E402
from playwright.async_api import async_playwright

BASE = scan.BASE
OUT = os.path.join(scan.OUT, 'reports')
REPORTS = ['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review']

async def main():
    os.makedirs(OUT, exist_ok=True)
    only = sys.argv[2].split(',') if len(sys.argv) > 2 else None
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=['--no-sandbox'])
        ctx = await b.new_context(viewport={'width': 1366, 'height': 900}, service_workers='block', locale='he-IL', accept_downloads=True)
        await ctx.route(re.compile(r'.*/(rest|auth|functions)/v1/.*'), scan.answer)
        await ctx.add_init_script(f"for (const k of ['sb-127-auth-token','sb-localhost-auth-token']) localStorage.setItem(k, {json.dumps(json.dumps(scan.SESSION))})")
        # the page the app would print is kept instead of being sent to a printer
        await ctx.add_init_script("window.__printed = []; const d = Object.getOwnPropertyDescriptor(HTMLIFrameElement.prototype, 'srcdoc'); Object.defineProperty(HTMLIFrameElement.prototype, 'srcdoc', { set(v) { window.__printed.push(v); d.set.call(this, v) }, get() { return d.get.call(this) } })")
        for r in REPORTS:
            if only and r not in only: continue
            pg = await ctx.new_page(); scan.BENCH['variant'] = 'on'
            await pg.goto(f'{BASE}/reports?r={r}'); await pg.wait_for_timeout(1200)
            async with pg.expect_download() as dl:
                await pg.get_by_role('button', name=re.compile('Excel')).click()
            d = await dl.value
            await d.save_as(f'{OUT}/{r}.xlsx')
            await pg.get_by_role('button', name=re.compile('PDF')).click(); await pg.wait_for_timeout(900)
            html = await pg.evaluate('window.__printed[window.__printed.length - 1] || null')
            if html:
                open(f'{OUT}/{r}.html', 'w', encoding='utf-8').write(html)
                pr = await ctx.new_page()
                await pr.route('**/print-page', lambda route: route.fulfill(status=200, content_type='text/html; charset=utf-8', body=html))
                await pr.goto(BASE + '/print-page', wait_until='networkidle')
                await pr.evaluate('document.fonts.ready.then(() => 1)')
                await pr.pdf(path=f'{OUT}/{r}.pdf', prefer_css_page_size=True, print_background=False)   # as a print window with "background graphics" off
                await pr.close()
            print('ok  ', r, d.suggested_filename, '· pdf' if html else '· NO PDF')
            await pg.close()
        await b.close()

if __name__ == '__main__':
    asyncio.run(main())
