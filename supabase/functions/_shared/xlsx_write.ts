// The writer of the system's own workbooks (Hadera Next/…xlsx): a small Office Open XML writer with no imports, so the
// same file runs in the Edge Function (Deno) and in the tests. Why not a library: write-excel-file has no hidden column,
// no data validation and no sheet protection of its own; ExcelJS has all three but does not load in Deno without
// system rights (its zip code asks for umask at import time) and its browser bundle does not run in Deno at all.
// What it writes (ECMA-376, SpreadsheetML): right-to-left sheets, a frozen title row (and the name column), column
// widths, a hidden id column, number formats (shekels #,##0.00, dates dd.mm.yyyy as real date serials, whole numbers),
// data validation (yes/no list, number and date ranges) on the editable cells only, sheet protection with only the
// editable cells unlocked (no password: it guards against slips, not against a person; the database checks everything
// again), an explanations sheet, and a very hidden sheet that marks the workbook as the system's.
// The zip is "stored" (no compression): the files are small, and nothing here depends on a compression API.
import type { WbCol, WbContent, WbRow } from './workbooks.ts'

export const MARKER_SHEET = 'hadera_next'
export const EXPLAIN_SHEET = 'הסברים'
const MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
const REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'

// ───────── values ─────────
/** text for XML: the five escapes, and no character XML does not allow */
export function xmlText(s: string): string {
  // deno-lint-ignore no-control-regex
  return s.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F￾￿]/g, '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
}
/** agorot (canonical text) to the shekel number Excel stores, written exactly: "150050" → "1500.50" */
export function shekels(agorot: string): string {
  if (!/^-?\d+$/.test(agorot)) throw new Error('money')
  const neg = agorot.startsWith('-'), d = (neg ? agorot.slice(1) : agorot).padStart(3, '0')
  return `${neg ? '-' : ''}${d.slice(0, -2).replace(/^0+(?=\d)/, '')}.${d.slice(-2)}`
}
/** YYYY-MM-DD to Excel's date serial (days from 1899-12-30), by calendar arithmetic only: no time zone can move it */
export function dateSerial(iso: string): number {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso)
  if (!m) throw new Error('date')
  const t = Date.UTC(+m[1], +m[2] - 1, +m[3])
  const back = new Date(t).toISOString().slice(0, 10)
  if (back !== iso) throw new Error('date')
  return Math.round((t - Date.UTC(1899, 11, 30)) / 86_400_000)
}
/** column letters of a 0-based index: 0 → A, 26 → AA */
export function colName(i: number): string {
  let s = '', n = i + 1
  while (n > 0) { const r = (n - 1) % 26; s = String.fromCharCode(65 + r) + s; n = Math.floor((n - 1) / 26) }
  return s
}

// ───────── styles: one place for every look a cell can have ─────────
// cellXfs: 0 normal · 1 title row · then for each number format (general, whole, shekels, date): locked, editable, total
// · 14 wrapped text · 15 bold wrapped text
const FMTS = [0, 1, 4, 164] as const
type Variant = 0 | 1 | 2
function fmtOf(t: WbCol['type']): number { return t === 'int' ? 1 : t === 'money' ? 2 : t === 'date' ? 3 : 0 }
function styleOf(t: WbCol['type'], v: Variant): number { return 2 + fmtOf(t) * 3 + v }
const S_HEAD = 1, S_WRAP = 14, S_WRAP_BOLD = 15
function stylesXml(): string {
  const xf: string[] = ['<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>',
    '<xf numFmtId="0" fontId="1" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment wrapText="1" vertical="center"/></xf>']
  for (const f of FMTS) {
    xf.push(`<xf numFmtId="${f}" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1"/>`)
    xf.push(`<xf numFmtId="${f}" fontId="0" fillId="2" borderId="1" xfId="0" applyNumberFormat="1" applyFill="1" applyBorder="1" applyProtection="1"><protection locked="0"/></xf>`)
    xf.push(`<xf numFmtId="${f}" fontId="1" fillId="3" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1"/>`)
  }
  xf.push('<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment wrapText="1" vertical="top"/></xf>')
  xf.push('<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment wrapText="1" vertical="top"/></xf>')
  const side = (n: string) => `<${n} style="thin"><color rgb="FFBFBFBF"/></${n}>`
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<styleSheet xmlns="${MAIN}">`
    + '<numFmts count="1"><numFmt numFmtId="164" formatCode="dd.mm.yyyy"/></numFmts>'
    + '<fonts count="2"><font><sz val="11"/><name val="Arial"/><family val="2"/></font><font><b/><sz val="11"/><name val="Arial"/><family val="2"/></font></fonts>'
    + '<fills count="4"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>'
    + '<fill><patternFill patternType="solid"><fgColor rgb="FFFFF2CC"/><bgColor indexed="64"/></patternFill></fill>'
    + '<fill><patternFill patternType="solid"><fgColor rgb="FFE7E6E6"/><bgColor indexed="64"/></patternFill></fill></fills>'
    + `<borders count="2"><border><left/><right/><top/><bottom/><diagonal/></border><border>${side('left')}${side('right')}${side('top')}${side('bottom')}<diagonal/></border></borders>`
    + '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    + `<cellXfs count="${xf.length}">${xf.join('')}</cellXfs>`
    + '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>'
}

// ───────── cells ─────────
function strCell(ref: string, s: string, style: number): string {
  return `<c r="${ref}" s="${style}" t="inlineStr"><is><t xml:space="preserve">${xmlText(s)}</t></is></c>`
}
function numCell(ref: string, n: string, style: number): string { return `<c r="${ref}" s="${style}"><v>${n}</v></c>` }
/** one cell of a column, from its canonical text */
export function cellXml(col: WbCol, ref: string, value: string | null | undefined, v: Variant): string {
  const style = styleOf(col.type, v)
  if (value == null || value === '') return `<c r="${ref}" s="${style}"/>`
  switch (col.type) {
    case 'money': return numCell(ref, shekels(value), style)
    case 'date': return numCell(ref, String(dateSerial(value)), style)
    case 'int': if (!/^-?\d+$/.test(value)) throw new Error('int'); return numCell(ref, value, style)
    case 'num': if (!/^-?\d+(\.\d+)?$/.test(value)) throw new Error('num'); return numCell(ref, value, style)
    case 'yesno': return strCell(ref, value === 'true' ? 'כן' : value === 'false' ? 'לא' : value, style)
    default: return strCell(ref, value, style)
  }
}

/** consecutive rows of one column as ranges: F2:F9 F12 */
function sqref(col: string, rows: number[]): string {
  const out: string[] = []
  for (let i = 0; i < rows.length; ) {
    let j = i
    while (j + 1 < rows.length && rows[j + 1] === rows[j] + 1) j++
    out.push(i === j ? `${col}${rows[i]}` : `${col}${rows[i]}:${col}${rows[j]}`)
    i = j + 1
  }
  return out.join(' ')
}
/** What Excel lets into a date cell: a real date in the range, or the date typed as text the way the workbook shows it
 *  (31.05.2027). An Excel set to another region (month first) reads such typing as text and would refuse it as "not a
 *  date"; the system reads both, and refuses an impossible date itself. `cell` is the first cell of the range. */
export function dateRule(cell: string, min: number, max: number): string {
  const digits = `SUBSTITUTE(SUBSTITUTE(SUBSTITUTE(${cell},".",""),"/",""),"-","")`
  return `OR(AND(ISNUMBER(${cell}),${cell}>=${min},${cell}<=${max}),AND(ISTEXT(${cell}),LEN(${cell})>=8,LEN(${cell})<=10,ISNUMBER(VALUE(${digits}))))`
}
function validation(col: WbCol, ref: string): string {
  const err = (title: string, text: string) => `showErrorMessage="1" errorStyle="stop" errorTitle="${xmlText(title)}" error="${xmlText(text)}" showInputMessage="1" promptTitle="${xmlText(col.title)}" prompt="${xmlText(col.help.slice(0, 250))}"`
  switch (col.type) {
    case 'yesno': return `<dataValidation type="list" allowBlank="1" ${err('כן או לא', 'בתא הזה כותבים רק כן או לא.')} sqref="${ref}"><formula1>"כן,לא"</formula1></dataValidation>`
    case 'money': return `<dataValidation type="decimal" operator="between" allowBlank="1" ${err('סכום לא תקין', `סכום בשקלים בין ${col.min ?? '0'} ל‑${col.max}.`)} sqref="${ref}"><formula1>${col.min ?? '0'}</formula1><formula2>${col.max}</formula2></dataValidation>`
    case 'num': return `<dataValidation type="decimal" operator="between" allowBlank="1" ${err('מספר לא תקין', `מספר בין ${col.min ?? '0'} ל‑${col.max}.`)} sqref="${ref}"><formula1>${col.min ?? '0'}</formula1><formula2>${col.max}</formula2></dataValidation>`
    case 'date': return `<dataValidation type="custom" allowBlank="1" ${err('תאריך לא תקין', 'כותבים תאריך עם נקודות, יום.חודש.שנה: 31.05.2027.')} sqref="${ref}"><formula1>${xmlText(dateRule(ref.split(' ')[0].split(':')[0], dateSerial(col.min ?? '2000-01-01'), dateSerial(col.max ?? '2100-12-31')))}</formula1></dataValidation>`
    default: return ''
  }
}
const PROTECT = '<sheetProtection sheet="1" objects="1" scenarios="1" formatColumns="0" formatRows="0"/>'

function dataSheetXml(c: WbContent): string {
  const cols = c.layout
  const all: WbRow[] = [...c.rows, ...(c.totals ? [c.totals] : [])]
  const rows: string[] = [`<row r="1" ht="32" customHeight="1">${cols.map((col, i) => strCell(`${colName(i)}1`, col.title, S_HEAD)).join('')}</row>`]
  const editRows = new Map<string, number[]>()
  all.forEach((r, k) => {
    const n = k + 2, total = c.totals != null && r === c.totals
    rows.push(`<row r="${n}">${cols.map((col, i) => {
      const ref = `${colName(i)}${n}`
      if (col.type === 'id') return strCell(ref, r.id, styleOf('text', total ? 2 : 0))
      const editable = !total && col.editable && r.edit.includes(col.key)
      if (editable) { const l = editRows.get(col.key) ?? []; l.push(n); editRows.set(col.key, l) }
      return cellXml(col, ref, r.cells[col.key], total ? 2 : editable ? 1 : 0)
    }).join('')}</row>`)
  })
  const dv = cols.map((col, i) => editRows.has(col.key) ? validation(col, sqref(colName(i), editRows.get(col.key)!)) : '').filter(Boolean)
  const width = cols.map((col, i) => `<col min="${i + 1}" max="${i + 1}" width="${col.width}" customWidth="1"${col.type === 'id' ? ' hidden="1"' : ''}/>`).join('')
  // the title row and the columns up to the name stay in place while the sheet scrolls
  const xSplit = Math.max(cols.findIndex(x => x.key === 'name') + 1, 0)
  const pane = `<pane xSplit="${xSplit}" ySplit="1" topLeftCell="${colName(xSplit)}2" activePane="bottomRight" state="frozen"/>`
    + `<selection pane="topRight"/><selection pane="bottomLeft"/><selection pane="bottomRight" activeCell="${colName(xSplit)}2" sqref="${colName(xSplit)}2"/>`
  const last = `${colName(cols.length - 1)}${all.length + 1}`
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + `<dimension ref="A1:${last}"/><sheetViews><sheetView rightToLeft="1" tabSelected="1" workbookViewId="0">${pane}</sheetView></sheetViews>`
    + `<sheetFormatPr defaultRowHeight="15"/><cols>${width}</cols><sheetData>${rows.join('')}</sheetData>${PROTECT}`
    + (dv.length ? `<dataValidations count="${dv.length}">${dv.join('')}</dataValidations>` : '')
    + '<pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>'
}

function explainSheetXml(c: WbContent): string {
  const rows: string[] = [], merges: string[] = []
  let n = 1
  rows.push(`<row r="${n}">${strCell(`A${n}`, `${c.title} – הסברים`, S_WRAP_BOLD)}</row>`); merges.push(`A${n}:C${n}`); n++
  for (const line of c.explain) { rows.push(`<row r="${n}" ht="36" customHeight="1">${strCell(`A${n}`, line, S_WRAP)}</row>`); merges.push(`A${n}:C${n}`); n++ }
  n++
  rows.push(`<row r="${n}">${strCell(`A${n}`, 'עמודה', S_HEAD)}${strCell(`B${n}`, 'מה יש בה', S_HEAD)}${strCell(`C${n}`, 'אפשר לשנות', S_HEAD)}</row>`); n++
  for (const col of c.layout) {
    const title = col.key.startsWith('m:') ? `${col.title} (כל חודש)` : col.title
    if (col.key.startsWith('m:') && c.layout.findIndex(x => x.key.startsWith('m:')) !== c.layout.indexOf(col)) continue
    rows.push(`<row r="${n}">${strCell(`A${n}`, title, S_WRAP)}${strCell(`B${n}`, col.help, S_WRAP)}${strCell(`C${n}`, col.editable ? 'כן' : 'לא', S_WRAP)}</row>`); n++
  }
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + `<sheetViews><sheetView rightToLeft="1" workbookViewId="0"/></sheetViews><sheetFormatPr defaultRowHeight="15"/>`
    + '<cols><col min="1" max="1" width="30" customWidth="1"/><col min="2" max="2" width="90" customWidth="1"/><col min="3" max="3" width="13" customWidth="1"/></cols>'
    + `<sheetData>${rows.join('')}</sheetData>${PROTECT}<mergeCells count="${merges.length}">${merges.map(m => `<mergeCell ref="${m}"/>`).join('')}</mergeCells>`
    + '<pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>'
}

function markerSheetXml(c: WbContent): string {
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}"><sheetData>`
    + `<row r="1">${strCell('A1', 'Hadera Next', 0)}</row><row r="2">${strCell('A2', c.key, 0)}</row><row r="3">${strCell('A3', 'v1', 0)}</row>`
    + `</sheetData>${PROTECT}</worksheet>`
}

/** The workbook's bytes (.xlsx) from the content the database gives (workbook_plan). */
export function writeWorkbook(c: WbContent): Uint8Array {
  if (!c.layout.length || c.layout[0].type !== 'id') throw new Error('layout')
  const sheets = [c.sheet, EXPLAIN_SHEET, MARKER_SHEET]
  const files: [string, string][] = [
    ['[Content_Types].xml', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">`
      + '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
      + '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      + sheets.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join('')
      + '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>'],
    ['_rels/.rels', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">`
      + `<Relationship Id="rId1" Type="${REL}/officeDocument" Target="xl/workbook.xml"/></Relationships>`],
    ['xl/workbook.xml', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<workbook xmlns="${MAIN}" xmlns:r="${REL}">`
      + '<workbookPr/><bookViews><workbookView activeTab="0"/></bookViews><sheets>'
      + sheets.map((n, i) => `<sheet name="${xmlText(n)}" sheetId="${i + 1}"${n === MARKER_SHEET ? ' state="veryHidden"' : ''} r:id="rId${i + 1}"/>`).join('')
      + '</sheets></workbook>'],
    ['xl/_rels/workbook.xml.rels', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">`
      + sheets.map((_, i) => `<Relationship Id="rId${i + 1}" Type="${REL}/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')
      + `<Relationship Id="rId${sheets.length + 1}" Type="${REL}/styles" Target="styles.xml"/></Relationships>`],
    ['xl/styles.xml', stylesXml()],
    ['xl/worksheets/sheet1.xml', dataSheetXml(c)],
    ['xl/worksheets/sheet2.xml', explainSheetXml(c)],
    ['xl/worksheets/sheet3.xml', markerSheetXml(c)],
  ]
  return zipStored(files.map(([name, text]) => [name, new TextEncoder().encode(text)]))
}

// ───────── zip, stored ─────────
const CRC = (() => { const t = new Uint32Array(256); for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0 } return t })()
export function crc32(b: Uint8Array): number { let c = 0xFFFFFFFF; for (let i = 0; i < b.length; i++) c = CRC[(c ^ b[i]) & 0xFF] ^ (c >>> 8); return (c ^ 0xFFFFFFFF) >>> 0 }
export function zipStored(files: [string, Uint8Array][]): Uint8Array {
  const enc = new TextEncoder(), parts: Uint8Array[] = [], central: Uint8Array[] = []
  let offset = 0
  for (const [name, data] of files) {
    const nb = enc.encode(name), crc = crc32(data)
    const head = new Uint8Array(30 + nb.length), h = new DataView(head.buffer)
    h.setUint32(0, 0x04034b50, true); h.setUint16(4, 20, true); h.setUint16(6, 0x0800, true); h.setUint16(8, 0, true)
    h.setUint16(10, 0, true); h.setUint16(12, 0x21, true); h.setUint32(14, crc, true); h.setUint32(18, data.length, true); h.setUint32(22, data.length, true)
    h.setUint16(26, nb.length, true); h.setUint16(28, 0, true); head.set(nb, 30)
    const cen = new Uint8Array(46 + nb.length), d = new DataView(cen.buffer)
    d.setUint32(0, 0x02014b50, true); d.setUint16(4, 20, true); d.setUint16(6, 20, true); d.setUint16(8, 0x0800, true); d.setUint16(10, 0, true)
    d.setUint16(12, 0, true); d.setUint16(14, 0x21, true); d.setUint32(16, crc, true); d.setUint32(20, data.length, true); d.setUint32(24, data.length, true)
    d.setUint16(28, nb.length, true); d.setUint32(42, offset, true); cen.set(nb, 46)
    parts.push(head, data); central.push(cen); offset += head.length + data.length
  }
  const size = central.reduce((a, x) => a + x.length, 0)
  const end = new Uint8Array(22), e = new DataView(end.buffer)
  e.setUint32(0, 0x06054b50, true); e.setUint16(8, files.length, true); e.setUint16(10, files.length, true); e.setUint32(12, size, true); e.setUint32(16, offset, true)
  const all = [...parts, ...central, end], out = new Uint8Array(all.reduce((a, x) => a + x.length, 0))
  let p = 0
  for (const x of all) { out.set(x, p); p += x.length }
  return out
}
