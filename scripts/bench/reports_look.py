"""The look of every report's Excel file, cell by cell: what a person sees when the file opens and when it is printed.
Run by run-reports.sh after the files are saved.   Usage: python3 scripts/bench/reports_look.py [folder]"""
import glob, sys, re, zipfile
import openpyxl
from openpyxl.cell.cell import MergedCell
from openpyxl.utils import get_column_letter as L

folder = sys.argv[1] if len(sys.argv) > 1 else '/tmp/hn-bench/reports'
bad = []
files = sorted(glob.glob(f'{folder}/*.xlsx'))
for f in files:
    name = f.split('/')[-1][:-5]
    wb = openpyxl.load_workbook(f)
    raw = zipfile.ZipFile(f)
    def no(what): bad.append(f'{name}: {what}')
    for si, ws in enumerate(wb.worksheets):
        xml = raw.read(f'xl/worksheets/sheet{si + 1}.xml').decode()
        where = f'"{ws.title}"'
        if 'rightToLeft="1"' not in xml or 'showGridLines="0"' not in xml: no(f'{where} not right to left or shows the grid')
        if 'fitToPage="1"' not in xml or 'fitToWidth="1"' not in xml or 'paperSize="9"' not in xml: no(f'{where} is not set up for an A4 page, fitted to its width')
        if not ws.print_title_rows: no(f'{where} header row does not repeat on every printed page') if si < len(wb.worksheets) - 1 else None
        # Excel reads digits after a font size as part of the size ("&8" + "14.12" is size 814): a font's name must close it
        if re.search(r'&amp;\d+(?!&amp;&quot;)', xml.split('<headerFooter>')[1] if '<headerFooter>' in xml else ''): no(f'{where} page footer: a font size that the text after it can run into')
        head = int(ws.freeze_panes[1:]) - 1 if ws.freeze_panes else 0
        if not head: no(f'{where} header row is not frozen'); continue
        # one family, and sizes that set the order of reading
        fonts = {c.font.name for r in ws.iter_rows() for c in r if c.value is not None}
        if fonts != {'Arial'}: no(f'{where} fonts {fonts}')
        size = lambda ref: ws[ref].font.sz
        last = si == len(wb.worksheets) - 1   # the explanations: no small print under the title
        if not (size('A2') > size('A1') > size(f'A{head}') >= 11 and (last or size('A3') < 11)): no(f'{where} sizes out of order: title {size("A2")}, club {size("A1")}, header {size(f"A{head}")}, small print {size("A3")}')
        if not all(ws.cell(r, 1).alignment.wrap_text for r in range(2, head - 1) if ws.cell(r, 1).value): no(f'{where} a line above the table does not wrap (a long title is cut in a narrow table)')
        if not all(ws.cell(head, c).font.b and ws.cell(head, c).font.color.rgb == 'FFFFFFFF' for c in range(1, ws.max_column + 1)): no(f'{where} header is not bold white')
        # every row has its own height, every cell is centred top to bottom
        low = [r for r in range(1, ws.max_row + 1) if not ws.row_dimensions[r].height]
        if low: no(f'{where} rows without a height: {low[:5]}')
        if any(ws.row_dimensions[r].height < 22 for r in range(head, ws.max_row + 1)): no(f'{where} a table row lower than 22 points')
        off = [c.coordinate for r in ws.iter_rows(min_row=1) for c in r if not isinstance(c, MergedCell) and c.has_style and c.alignment.vertical != 'center']
        if off: no(f'{where} cells not centred top to bottom: {off[:5]}')
        # a column's header and its values sit the same way; numbers and dates in the middle
        for c in range(1, ws.max_column + 1):
            h = ws.cell(head, c).alignment.horizontal
            vals = [ws.cell(r, c) for r in range(head + 1, ws.max_row + 1)]
            sides = {v.alignment.horizontal for v in vals}
            if len(vals) and sides != {h}: no(f'{where} column {L(c)}: header {h}, values {sides}')
            if any(not isinstance(v.value, str) and v.value is not None and v.alignment.horizontal != 'center' for v in vals): no(f'{where} column {L(c)}: a number or a date is not centred')
            if any(not isinstance(v.value, str) and v.value is not None and v.alignment.readingOrder != 1 for v in vals): no(f'{where} column {L(c)}: a number or a date is not read left to right')
            # nothing is cut: one line of the widest value fits, or the cell wraps and the row is high enough for it
            if any(isinstance(v.value, str) and not v.alignment.wrap_text for v in vals): no(f'{where} column {L(c)}: text that does not wrap')
            # a format of optional decimals leaves a dot after a whole number in Excel ("10.")
            if any('.#' in (v.number_format or '') for v in vals): no(f'{where} column {L(c)}: a number format that leaves a dot after a whole number')
        if isinstance(ws.cell(head + 1, 1).value, str) and ws.cell(head, 1).alignment.horizontal != 'right': no(f'{where} the first column, of names, does not start at the reading side')
        # a figure in the summary never leaves its name
        for r in range(1, head):
            v = ws.cell(r, 1).value
            if isinstance(v, str) and ws.cell(r, 1).font.b and r > 2 and re.search(r': \S', v): no(f'{where} summary line: a breaking space between a name and its figure')
print(f'{len(files)} files; ' + (f'{len(bad)} problems:\n  ' + '\n  '.join(bad) if bad else 'look: all in order'))
sys.exit(1 if bad or not files else 0)
