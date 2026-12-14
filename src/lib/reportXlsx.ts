// A report as an Excel workbook that is ready to print: written here, part by part (Office Open XML), because the look
// and the page set-up a printed report needs are not in write-excel-file (no fit to the page's width, no header row
// repeated on every page, no page footer). The zip and the escaping are the ones the system's own workbooks use
// (supabase/functions/_shared/xlsx_write.ts), which Excel Online opens.
// Every sheet: right to left · the club's band, the report's title, the filters, when and who, the summary · a dark
// header row that stays in place on the screen and repeats on every printed page · thin lines, every second row
// shaded, team totals and the grand total set apart · real numbers (₪), real dates shown dd.mm.yyyy · A4, the page's
// width fitted, landscape for a wide table, "עמוד X מתוך Y" at the foot. The last sheet explains every column.
import { colName, dateSerial, xmlText, zipStored } from '../../supabase/functions/_shared/xlsx_write'
import type { Cell, CellType, Model, Section } from './reports'
import { cellText, filterWords, whenText } from './reports'
import { t } from '../i18n'

const MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
const REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
const RED = 'FFC0181E', INK = 'FF1B1B1F', PAPER = 'FFF3F0EA', ZEBRA = 'FFFAF8F5', TOTAL = 'FFE4DFD6', LINE = 'FFD9D4CB', GREY = 'FF5E5E66'

/** a sheet name Excel accepts: at most 31 characters, none of [ ] / \ : * ? */
export const sheetName = (s: string) => s.replace(/[[\]/\\:*?]/g, ' ').slice(0, 31).trim() || 'Sheet'

// ───────── styles ─────────
// 0 plain · 1 club band · 2 report title · 3 meta line · 4 summary line · 5 header · 6 explanation text · 7 explanation column name
// then, for each kind of row (plain, shaded, team total, grand total) and each kind of value: BODY + kind * KINDS + value
const S = { band: 1, title: 2, meta: 3, summary: 4, head: 5, explain: 6, explainName: 7 } as const
const BODY = 8
type Value = 'text' | 'int' | 'money' | 'money2' | 'date' | 'num'
const VALUES: Value[] = ['text', 'int', 'money', 'money2', 'date', 'num']
const FMT: Record<Value, number> = { text: 0, int: 3, money: 165, money2: 166, date: 164, num: 167 }
const styleOf = (row: 0 | 1 | 2 | 3, v: Value) => BODY + row * VALUES.length + VALUES.indexOf(v)

function stylesXml(): string {
  const font = (o: { b?: boolean; sz: number; color?: string }) => `<font>${o.b ? '<b/>' : ''}<sz val="${o.sz}"/>${o.color ? `<color rgb="${o.color}"/>` : ''}<name val="Arial"/><family val="2"/></font>`
  const fonts = [font({ sz: 10 }), font({ b: true, sz: 10 }), font({ b: true, sz: 14, color: 'FFFFFFFF' }), font({ b: true, sz: 16, color: INK }), font({ sz: 9, color: GREY }), font({ b: true, sz: 10, color: 'FFFFFFFF' })]
  const solid = (c: string) => `<fill><patternFill patternType="solid"><fgColor rgb="${c}"/><bgColor indexed="64"/></patternFill></fill>`
  const fills = ['<fill><patternFill patternType="none"/></fill>', '<fill><patternFill patternType="gray125"/></fill>', solid(RED), solid(INK), solid(ZEBRA), solid(PAPER), solid(TOTAL)]
  const side = (n: string, style: string, c: string) => `<${n} style="${style}"><color rgb="${c}"/></${n}>`
  const borders = ['<border><left/><right/><top/><bottom/><diagonal/></border>',
    `<border>${side('left', 'thin', LINE)}${side('right', 'thin', LINE)}${side('top', 'thin', LINE)}${side('bottom', 'thin', LINE)}<diagonal/></border>`,
    `<border>${side('left', 'thin', LINE)}${side('right', 'thin', LINE)}${side('top', 'medium', INK)}${side('bottom', 'thin', INK)}<diagonal/></border>`,
    `<border><left/><right/><top/>${side('bottom', 'medium', RED)}<diagonal/></border>`]
  const xf = (o: { fmt?: number; font?: number; fill?: number; border?: number; h?: string; wrap?: boolean; v?: string; indent?: number }) =>
    `<xf numFmtId="${o.fmt ?? 0}" fontId="${o.font ?? 0}" fillId="${o.fill ?? 0}" borderId="${o.border ?? 0}" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">`
    + `<alignment${o.h ? ` horizontal="${o.h}"` : ''} vertical="${o.v ?? 'center'}"${o.wrap ? ' wrapText="1"' : ''}${o.indent ? ` indent="${o.indent}"` : ''} readingOrder="2"/></xf>`
  const xfs = [xf({}), xf({ font: 2, fill: 2, h: 'right', indent: 1 }), xf({ font: 3, h: 'right', border: 3 }), xf({ font: 4, h: 'right' }),
    xf({ font: 1, fill: 5, h: 'right', wrap: true, indent: 1 }), xf({ font: 5, fill: 3, border: 1, h: 'center', wrap: true }),
    xf({ border: 1, h: 'right', wrap: true, v: 'top' }), xf({ font: 1, border: 1, h: 'right', wrap: true, v: 'top' })]
  // a row's look: plain, shaded, a team's total, the grand total
  const rows = [{ font: 0, fill: 0, border: 1 }, { font: 0, fill: 4, border: 1 }, { font: 1, fill: 5, border: 1 }, { font: 1, fill: 6, border: 2 }]
  for (const r of rows) for (const v of VALUES) xfs.push(xf({ ...r, fmt: FMT[v], h: v === 'text' ? 'right' : v === 'date' ? 'center' : 'left', wrap: v === 'text', indent: v === 'date' ? 0 : 1 }))
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<styleSheet xmlns="${MAIN}">`
    + '<numFmts count="4"><numFmt numFmtId="164" formatCode="dd.mm.yyyy"/><numFmt numFmtId="165" formatCode="&quot;₪&quot; #,##0"/><numFmt numFmtId="166" formatCode="&quot;₪&quot; #,##0.00"/><numFmt numFmtId="167" formatCode="#,##0.##"/></numFmts>'
    + `<fonts count="${fonts.length}">${fonts.join('')}</fonts><fills count="${fills.length}">${fills.join('')}</fills><borders count="${borders.length}">${borders.join('')}</borders>`
    + '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    + `<cellXfs count="${xfs.length}">${xfs.join('')}</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`
}

// ───────── cells and rows ─────────
const str = (ref: string, s: string, style: number) => `<c r="${ref}" s="${style}" t="inlineStr"><is><t xml:space="preserve">${xmlText(s)}</t></is></c>`
const num = (ref: string, n: number, style: number) => `<c r="${ref}" s="${style}"><v>${n}</v></c>`
const blank = (ref: string, style: number) => `<c r="${ref}" s="${style}"/>`
/** one line across the whole width: the text in the first cell, the look on all of them, and the merge */
function across(n: number, width: number, text: string, style: number, height: number, merges: string[]): string {
  const cells = [str(`A${n}`, text, style)]
  for (let i = 1; i < width; i++) cells.push(blank(`${colName(i)}${n}`, style))
  if (width > 1) merges.push(`A${n}:${colName(width - 1)}${n}`)
  return `<row r="${n}" ht="${height}" customHeight="1">${cells.join('')}</row>`
}
/** which look a column's values take: money with agorot only where some value has them; a whole "num" stays whole */
function valueOf(type: CellType, cells: Cell[]): Value {
  if (type === 'money') return cells.some(c => c.v != null && Math.round(Number(c.v)) % 100 !== 0) ? 'money2' : 'money'
  return type === 'int' ? 'int' : type === 'date' ? 'date' : type === 'num' ? 'num' : 'text'
}
function cellXml(ref: string, c: Cell, v: Value, row: 0 | 1 | 2 | 3): string {
  if (c.v == null) return blank(ref, styleOf(row, v === 'date' ? 'text' : v))
  if (v === 'money' || v === 'money2') return num(ref, Number(c.v) / 100, styleOf(row, v))
  if (v === 'int' || v === 'num') return num(ref, Number(c.v), styleOf(row, v))
  if (v === 'date') return num(ref, dateSerial(String(c.v).slice(0, 10)), styleOf(row, 'date'))
  return str(ref, cellText(c), styleOf(row, 'text'))
}

interface Built { xml: string; titles: number }
function sheetXml(m: Model, sec: Section, first: boolean): Built {
  const h = m.head, w = Math.max(sec.cols.length, 1), merges: string[] = [], rows: string[] = []
  const chars = sec.cols.reduce((a, c) => a + Math.max(c.width, 8), 0) || 60
  let n = 1
  rows.push(across(n++, w, h.club, S.band, 30, merges))
  rows.push(across(n++, w, sec.title ? `${h.title} · ${sec.title}` : h.title, S.title, 32, merges))
  rows.push(across(n++, w, `${t('rep.h.filters')}: ${filterWords(h)}`, S.meta, 16, merges))
  rows.push(across(n++, w, t('rep.h.exported', { when: whenText(h.generated_at), by: h.by }), S.meta, 16, merges))
  if (m.summary.length) {
    const line = m.summary.map(s => `${s.label}: ${s.value}`).join('     ·     ')
    rows.push(across(n++, w, line, S.summary, 20 * Math.max(1, Math.ceil(line.length * 1.15 / chars)), merges))
  }
  rows.push(`<row r="${n++}" ht="8" customHeight="1"/>`)
  const head = n
  rows.push(`<row r="${n++}" ht="${sec.cols.some(c => c.label.length > c.width) ? 34 : 24}" customHeight="1">${sec.cols.map((c, i) => str(`${colName(i)}${head}`, c.label, S.head)).join('')}</row>`)
  if (!sec.rows.length) rows.push(across(n++, w, sec.empty ?? t('rep.empty'), styleOf(0, 'text'), 22, merges))
  const kinds = sec.cols.map((c, i) => valueOf(c.type, sec.rows.map(r => r.cells[i])))
  let plain = 0
  for (const r of sec.rows) {
    const look: 0 | 1 | 2 | 3 = r.total === 'all' ? 3 : r.total === 'team' ? 2 : (plain++ % 2 ? 1 : 0)
    rows.push(`<row r="${n}">${r.cells.map((c, i) => cellXml(`${colName(i)}${n}`, c, kinds[i], look)).join('')}</row>`); n++
  }
  const cols = sec.cols.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${Math.max(c.width, 8)}" customWidth="1"/>`).join('')
  const pane = `<pane ySplit="${head}" topLeftCell="A${head + 1}" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft" activeCell="A${head + 1}" sqref="A${head + 1}"/>`
  const foot = `&amp;C&amp;8${xmlText(`${t('rep.page')} &P ${t('rep.pageOf')} &N`)}&amp;R&amp;8${xmlText(`${h.club} · ${h.title}`.replace(/&/g, '&&'))}&amp;L&amp;8${xmlText(whenText(h.generated_at))}`
  const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>'
    + `<dimension ref="A1:${colName(w - 1)}${n - 1}"/><sheetViews><sheetView showGridLines="0" rightToLeft="1"${first ? ' tabSelected="1"' : ''} workbookViewId="0">${pane}</sheetView></sheetViews>`
    + `<sheetFormatPr defaultRowHeight="18"/>${cols ? `<cols>${cols}</cols>` : ''}<sheetData>${rows.join('')}</sheetData>`
    + (merges.length ? `<mergeCells count="${merges.length}">${merges.map(x => `<mergeCell ref="${x}"/>`).join('')}</mergeCells>` : '')
    + '<printOptions horizontalCentered="1"/><pageMargins left="0.4" right="0.4" top="0.5" bottom="0.65" header="0.3" footer="0.3"/>'
    + `<pageSetup paperSize="9" orientation="${m.wide ? 'landscape' : 'portrait'}" fitToWidth="1" fitToHeight="0"/>`
    + `<headerFooter><oddFooter>${foot}</oddFooter></headerFooter></worksheet>`
  return { xml, titles: head }
}

function explainXml(m: Model): string {
  const merges: string[] = [], rows: string[] = []
  let n = 1
  rows.push(across(n++, 2, m.head.club, S.band, 30, merges))
  rows.push(across(n++, 2, `${m.head.title} · ${t('rep.explainSheet')}`, S.title, 32, merges))
  rows.push(across(n++, 2, t('rep.explainIntro'), S.summary, 48, merges))
  rows.push(`<row r="${n++}" ht="8" customHeight="1"/>`)
  const head = n
  rows.push(`<row r="${n++}" ht="24" customHeight="1">${str(`A${head}`, t('rep.explainCol'), S.head)}${str(`B${head}`, t('rep.explainHow'), S.head)}</row>`)
  for (const x of m.explains) { rows.push(`<row r="${n}">${str(`A${n}`, x.col, S.explainName)}${str(`B${n}`, x.text, S.explain)}</row>`); n++ }
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>'
    + `<dimension ref="A1:B${n - 1}"/><sheetViews><sheetView showGridLines="0" rightToLeft="1" workbookViewId="0"><pane ySplit="${head}" topLeftCell="A${head + 1}" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft"/></sheetView></sheetViews>`
    + '<sheetFormatPr defaultRowHeight="18"/><cols><col min="1" max="1" width="26" customWidth="1"/><col min="2" max="2" width="96" customWidth="1"/></cols>'
    + `<sheetData>${rows.join('')}</sheetData><mergeCells count="${merges.length}">${merges.map(x => `<mergeCell ref="${x}"/>`).join('')}</mergeCells>`
    + '<printOptions horizontalCentered="1"/><pageMargins left="0.4" right="0.4" top="0.5" bottom="0.65" header="0.3" footer="0.3"/>'
    + '<pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/></worksheet>'
}

/** The report's workbook, as bytes (.xlsx). */
export function reportXlsx(m: Model): Uint8Array {
  const seen = new Set<string>()
  const names = [...m.sections.map(s => s.name), t('rep.explainSheet')].map(raw => {
    let name = sheetName(raw)
    for (let k = 2; seen.has(name); k++) name = `${sheetName(raw).slice(0, 28)} ${k}`
    seen.add(name); return name
  })
  const built = m.sections.map((s, i) => sheetXml(m, s, i === 0))
  const sheets = [...built.map(b => b.xml), explainXml(m)]
  // the header row of every sheet repeats at the top of every printed page
  const titles = built.map((b, i) => `<definedName name="_xlnm.Print_Titles" localSheetId="${i}">${xmlText(`'${names[i].replace(/'/g, "''")}'!$${b.titles}:$${b.titles}`)}</definedName>`).join('')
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
      + names.map((nm, i) => `<sheet name="${xmlText(nm)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('')
      + `</sheets>${titles ? `<definedNames>${titles}</definedNames>` : ''}</workbook>`],
    ['xl/_rels/workbook.xml.rels', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">`
      + sheets.map((_, i) => `<Relationship Id="rId${i + 1}" Type="${REL}/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')
      + `<Relationship Id="rId${sheets.length + 1}" Type="${REL}/styles" Target="styles.xml"/></Relationships>`],
    ['xl/styles.xml', stylesXml()],
    ...sheets.map((x, i) => [`xl/worksheets/sheet${i + 1}.xml`, x] as [string, string]),
  ]
  return zipStored(files.map(([name, text]) => [name, new TextEncoder().encode(text)]))
}
