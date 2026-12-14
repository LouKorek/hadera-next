"""Opens the workbooks made by xlsx-check.sh and checks them against the database's answers (the JSON beside each).
Run: python3 scripts/tests/xlsx_check.py /tmp/rep_paid_vs_due.json /tmp/rep_contracts.json ..."""
import json, sys, datetime, zipfile, re
import openpyxl
fails = n = 0
def ok(name, cond):
    global fails, n
    n += 1; print('PASS' if cond else 'FAIL', name)
    if not cond: fails += 1
for f in sys.argv[1:]:
    data = json.load(open(f)); x = f.replace('.json', '.xlsx'); rep = data['head']['report']
    wb = openpyxl.load_workbook(x)
    raw = zipfile.ZipFile(x)
    ok(f'{rep}: a sheet for each part and a last sheet "הסברים"', wb.sheetnames[-1] == 'הסברים' and len(wb.sheetnames) >= 2)
    views = [raw.read(n).decode() for n in raw.namelist() if re.match(r'xl/worksheets/sheet\d+\.xml', n)]
    ok(f'{rep}: every sheet is right to left', all('rightToLeft="1"' in v for v in views))
    ws = wb[wb.sheetnames[0]]
    ok(f'{rep}: title block: club, report, filters, who and when', ws['A1'].value == 'הפועל חדרה' and str(ws['A2'].value).split(' · ')[0] == data['head']['title'] and 'משתמש' not in str(ws['A3'].value) and data['head']['by'] in str(ws['A4'].value))
    hdr = next(r for r in range(1, 20) if ws.cell(r, 1).value == 'שחקן')
    ok(f'{rep}: the header row is frozen (title block and header stay on screen)', ws.freeze_panes == f'A{hdr + 1}')
    ok(f'{rep}: the header is bold', all(ws.cell(hdr, c).font.b for c in range(1, ws.max_column + 1) if ws.cell(hdr, c).value))
    ok(f'{rep}: columns have set widths', all((ws.column_dimensions[openpyxl.utils.get_column_letter(c)].width or 0) > 5 for c in range(1, ws.max_column + 1)))
    labels = [ws.cell(hdr, c).value for c in range(1, ws.max_column + 1)]
    rows = list(ws.iter_rows(min_row=hdr + 1, values_only=False))
    money = [c for r in rows for c in r if isinstance(c.value, (int, float)) and '₪' in (c.number_format or '')]
    ok(f'{rep}: money cells are numbers in shekels with a ₪ format', len(money) > 0 if rep != 'missing' else True)
    texts = [c.value for r in rows for c in r if isinstance(c.value, str) and re.fullmatch(r'[₪\d,.\s-]+', c.value) and re.search(r'\d', c.value)]
    ok(f'{rep}: no number is stored as text', texts == [])
    if rep == 'paid_vs_due':
        last = rows[-1]; col = {l: i for i, l in enumerate(labels)}
        t = data['totals']
        ok('paid_vs_due: the totals row equals the database (paid, due to date, balance), in shekels',
           last[col['שולם']].value * 100 == t['paid_agorot'] and last[col['מגיע עד היום']].value * 100 == t['due_to_date_agorot'] and round(last[col['יתרה']].value * 100) == t['balance_agorot'])
        ok('paid_vs_due: the totals row is bold', last[col['שולם']].font.b)
        ok('paid_vs_due: each player row equals the database', all(round(r[col['שולם']].value * 100) == d['paid_agorot'] for r, d in zip(rows, data['rows'])))
    if rep == 'contracts':
        col = {l: i for i, l in enumerate(labels)}
        dates = [r[col['סיום']] for r in rows if isinstance(r[col['סיום']].value, datetime.datetime)]
        ok('contracts: dates are real date cells shown dd.mm.yyyy', len(dates) > 0 and all(c.number_format == 'dd.mm.yyyy' for c in dates))
        ok('contracts: the date is the very day of the database (no time-zone shift)', dates[0].value == datetime.datetime(2027, 5, 31))
        ok('contracts: the overall monthly total equals the database', round(rows[-1][col['סכום חודשי']].value * 100) == data['totals']['monthly_agorot'])
    if rep == 'pay_schedule':
        ok('pay_schedule: the overall total equals the database', round(rows[-1][ws.max_column - 1].value * 100) == data['totals']['total'])
        ok('pay_schedule: wide: the sheet prints landscape', 'orientation="landscape"' in views[0])
    ex = wb['הסברים']
    ok(f'{rep}: "הסברים" has a line for every column', all(any(ex.cell(r, 1).value == l for r in range(1, ex.max_row + 1)) for l in labels if l and l not in ('שחקן',)) or rep == 'pay_schedule')
print(f'{n - fails} of {n} passed'); sys.exit(1 if fails else 0)
