"""The system's workbooks as Excel sees them: opened by openpyxl (a strict reader of the format) and by LibreOffice.
Run after workbook_dump.ts:  python3 scripts/tests/workbook_check.py /tmp/hn-workbooks
Checks: right to left, frozen title row and name column, hidden id column, widths, number formats, data validation on
exactly the editable cells, sheet protection with exactly the editable cells unlocked, the explanations sheet, the very
hidden marker sheet, every value equal to the database's content, and that LibreOffice opens and converts the file."""
import datetime, json, os, subprocess, sys, tempfile
from decimal import Decimal
import openpyxl
from openpyxl.utils import get_column_letter

d = sys.argv[1] if len(sys.argv) > 1 else '/tmp/hn-workbooks'
books = json.load(open(os.path.join(d, 'contents.json')))
fails = 0
def ok(name, cond):
    global fails
    print(('PASS' if cond else 'FAIL'), name)
    if not cond: fails += 1

for i, b in enumerate(books):
    path = os.path.join(d, f"{i}-{b['kind']}.xlsx")
    wb = openpyxl.load_workbook(path)
    n = b['name']
    ok(f'{n}: three sheets, the marker very hidden', wb.sheetnames == [b['sheet'], 'הסברים', 'hadera_next'] and wb['hadera_next'].sheet_state == 'veryHidden')
    ws = wb[b['sheet']]
    lay = b['layout']
    ok(f'{n}: right to left', ws.sheet_view.rightToLeft is True and wb['הסברים'].sheet_view.rightToLeft is True)
    name_col = [x['key'] for x in lay].index('name') + 1
    ok(f'{n}: title row and name column frozen', ws.freeze_panes == f'{get_column_letter(name_col + 1)}2')
    ok(f'{n}: id column hidden, titled', ws.column_dimensions['A'].hidden is True and ws['A1'].value == 'מזהה – לא לשנות')
    ok(f'{n}: widths', all(abs(ws.column_dimensions[get_column_letter(j + 1)].width - c['width']) < 0.01 for j, c in enumerate(lay)))
    ok(f'{n}: protected', ws.protection.sheet is True and wb['הסברים'].protection.sheet is True)
    rows = b['rows'] + ([b['totals']] if b.get('totals') else [])
    bad = []
    editable_cells = set()
    for r, row in enumerate(rows):
        total = b.get('totals') is not None and row is b['totals']
        for j, c in enumerate(lay):
            cell = ws.cell(row=r + 2, column=j + 1)
            v = row['id'] if c['type'] == 'id' else row['cells'].get(c['key'])
            ed = (not total) and c['editable'] and c['key'] in row['edit']
            if ed: editable_cells.add(cell.coordinate)
            if cell.protection.locked == ed: bad.append(f'lock {cell.coordinate}')
            if v is None:
                if cell.value not in (None, ''): bad.append(f'empty {cell.coordinate}')
                continue
            t = c['type']
            if t == 'money':
                good = Decimal(str(cell.value)) * 100 == Decimal(v) and cell.number_format == '#,##0.00'
            elif t == 'date':
                good = isinstance(cell.value, datetime.datetime) and cell.value.date().isoformat() == v and cell.number_format == 'dd.mm.yyyy'
            elif t == 'int':
                good = cell.value == int(v)
            elif t == 'num':
                good = Decimal(str(cell.value)) == Decimal(v)
            elif t == 'yesno':
                good = cell.value == {'true': 'כן', 'false': 'לא'}[v]
            else:
                good = cell.value == v
            if not good: bad.append(f'{cell.coordinate} {t} {cell.value!r} != {v!r}')
    ok(f'{n}: every value as in the database, locks right {bad[:3]}', not bad)
    dv_cells = set()
    for dv in ws.data_validations.dataValidation:
        for rng in dv.sqref.ranges:
            for row_cells in ws[rng.coord] if ':' in rng.coord else [[ws[rng.coord]]]:
                for c in (row_cells if isinstance(row_cells, tuple) else row_cells):
                    dv_cells.add(c.coordinate)
    ok(f'{n}: validation on exactly the editable cells ({len(editable_cells)})', dv_cells == editable_cells and len(editable_cells) > 0)
    kinds = {dv.type for dv in ws.data_validations.dataValidation}
    ok(f'{n}: validation kinds', kinds == ({'list', 'custom', 'decimal'} if b['kind'] == 'contracts' else {'decimal'}))
    ok(f'{n}: explanations sheet says what may be changed', any('תאים הצהובים' in str(c.value or '') for row in wb['הסברים'].iter_rows() for c in row))
    with tempfile.TemporaryDirectory() as tmp:
        r = subprocess.run(['soffice', '--headless', '--convert-to', 'csv', '--outdir', tmp, path], capture_output=True, text=True, timeout=120)
        out = [f for f in os.listdir(tmp) if f.endswith('.csv')]
        txt = open(os.path.join(tmp, out[0]), encoding='utf-8', errors='replace').read() if out else ''
        ok(f'{n}: LibreOffice opens and converts it', r.returncode == 0 and bool(out) and lay[1]['title'] in txt)
print('FAILED' if fails else 'ALL OK', fails)
sys.exit(1 if fails else 0)
