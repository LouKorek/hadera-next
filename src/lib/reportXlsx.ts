// A report as an Excel workbook that is ready to print: written here, part by part (Office Open XML), because the look
// and the page set-up a printed report needs are not in write-excel-file (no fit to the page's width, no header row
// repeated on every page, no page footer). The zip and the escaping are the ones the system's own workbooks use
// (supabase/functions/_shared/xlsx_write.ts), which Excel Online opens.
// Every sheet: right to left · the club's band, the report's title, the filters, when and who, the summary · a dark
// header row that stays in place on the screen and repeats on every printed page · thin lines, every second row
// shaded, team totals and the grand total set apart · real numbers (₪), real dates shown dd.mm.yyyy · A4, the page's
// width fitted, landscape for a wide table, "עמוד X מתוך Y" at the foot. The last sheet explains every column.
// Type: one family, Arial. A workbook cannot carry a font inside it, it can only name one, and the system's own font
// (Heebo) is on nobody's computer; Arial is the Hebrew font that Excel has on Windows, on a Mac, on a phone and on the
// web alike, so the sheet looks the same wherever it is opened. The sizes set the order of reading: title 20, club 14,
// table 11 (header and totals bold, the grand total 12), the small print 9.5.
// Cells: everything is centred top to bottom; a column's header and its values sit the same way (colAligns in
// reports.ts): the first column and long text at the reading side, everything else in the middle. Every row has a
// height of its own, worked out from its longest text, and a column is as wide as what is in it needs.
import { colName, dateSerial, xmlText, zipStored } from '../../supabase/functions/_shared/xlsx_write'
import type { Cell, CellType, Col, Model, Row, Section } from './reports'
import { cellText, colAligns, filterWords, whenText } from './reports'
import { t } from '../i18n'

const MAIN = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
const REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
const RED = 'FFC0181E', INK = 'FF1B1B1F', PAPER = 'FFF3F0EA', ZEBRA = 'FFFAF8F5', TOTAL = 'FFE4DFD6', LINE = 'FFD9D4CB', GREY = 'FF5E5E66'

/** a sheet name Excel accepts: at most 31 characters, none of [ ] / \ : * ? */
export const sheetName = (s: string) => s.replace(/[[\]/\\:*?]/g, ' ').slice(0, 31).trim() || 'Sheet'

// ───────── styles ─────────
// 0 plain · 1 club band · 2 report title · 3 meta line · 4 summary line · 5 header (centred) · 6 explanation text
// · 7 explanation column name · 8 header of a column that starts at the reading side
// then, for each kind of row (plain, shaded, team total, grand total) and each kind of value: BODY + kind * KINDS + value
const S = { band: 1, title: 2, meta: 3, summary: 4, head: 5, explain: 6, explainName: 7, headStart: 8 } as const
const BODY = 9
// text: at the reading side, wrapped · mid: short words, centred · the rest: numbers and dates, centred, read left to right
type Value = 'text' | 'mid' | 'int' | 'money' | 'money2' | 'date' | 'num'
const VALUES: Value[] = ['text', 'mid', 'int', 'money', 'money2', 'date', 'num']
// num: Excel's own General (10 and 9.5 as they are); a format of optional decimals would leave a dot after a whole number ("10.")
const FMT: Record<Value, number> = { text: 0, mid: 0, int: 3, money: 165, money2: 166, date: 164, num: 0 }
// heights in points: one line of the table's type, and what each kind of row starts from
// the least a table's width may be, in characters; and how much wider than the table's type a bold title of 20 and the small print of 9.5 are drawn
const MIN_WIDTH = 64, TITLE_WIDE = 20 / 11 * 1.08, SMALL_WIDE = 9.5 / 11
const LEADING = 14.25, H = { plain: 22, team: 24, all: 28, head: 30, band: 34, title: 42, meta: 17, summary: 26 } as const
const styleOf = (row: 0 | 1 | 2 | 3, v: Value) => BODY + row * VALUES.length + VALUES.indexOf(v)

function stylesXml(): string {
  const font = (o: { b?: boolean; sz: number; color?: string }) => `<font>${o.b ? '<b/>' : ''}<sz val="${o.sz}"/>${o.color ? `<color rgb="${o.color}"/>` : ''}<name val="Arial"/><family val="2"/></font>`
  // 0 table · 1 table, bold · 2 club band · 3 report title · 4 small print · 5 header · 6 grand total
  const fonts = [font({ sz: 11 }), font({ b: true, sz: 11 }), font({ b: true, sz: 14, color: 'FFFFFFFF' }), font({ b: true, sz: 20, color: INK }), font({ sz: 9.5, color: GREY }), font({ b: true, sz: 11, color: 'FFFFFFFF' }), font({ b: true, sz: 12 })]
  const solid = (c: string) => `<fill><patternFill patternType="solid"><fgColor rgb="${c}"/><bgColor indexed="64"/></patternFill></fill>`
  const fills = ['<fill><patternFill patternType="none"/></fill>', '<fill><patternFill patternType="gray125"/></fill>', solid(RED), solid(INK), solid(ZEBRA), solid(PAPER), solid(TOTAL)]
  const side = (n: string, style: string, c: string) => `<${n} style="${style}"><color rgb="${c}"/></${n}>`
  const borders = ['<border><left/><right/><top/><bottom/><diagonal/></border>',
    `<border>${side('left', 'thin', LINE)}${side('right', 'thin', LINE)}${side('top', 'thin', LINE)}${side('bottom', 'thin', LINE)}<diagonal/></border>`,
    `<border>${side('left', 'thin', LINE)}${side('right', 'thin', LINE)}${side('top', 'medium', INK)}${side('bottom', 'thin', INK)}<diagonal/></border>`,
    `<border><left/><right/><top/>${side('bottom', 'medium', RED)}<diagonal/></border>`]
  // ltr: a number or a date is read left to right whatever the sheet's direction, so "₪ 1,500" is drawn the same in every Excel
  const xf = (o: { fmt?: number; font?: number; fill?: number; border?: number; h?: string; wrap?: boolean; indent?: number; ltr?: boolean }) =>
    `<xf numFmtId="${o.fmt ?? 0}" fontId="${o.font ?? 0}" fillId="${o.fill ?? 0}" borderId="${o.border ?? 0}" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">`
    + `<alignment${o.h ? ` horizontal="${o.h}"` : ''} vertical="center"${o.wrap ? ' wrapText="1"' : ''}${o.indent ? ` indent="${o.indent}"` : ''} readingOrder="${o.ltr ? 1 : 2}"/></xf>`
  const xfs = [xf({}), xf({ font: 2, fill: 2, h: 'right', indent: 1 }), xf({ font: 3, h: 'right', border: 3, wrap: true }), xf({ font: 4, h: 'right', wrap: true }),
    xf({ font: 1, fill: 5, h: 'right', wrap: true, indent: 1 }), xf({ font: 5, fill: 3, border: 1, h: 'center', wrap: true }),
    xf({ border: 1, h: 'right', wrap: true, indent: 1 }), xf({ font: 1, border: 1, h: 'right', wrap: true, indent: 1 }),
    xf({ font: 5, fill: 3, border: 1, h: 'right', wrap: true, indent: 1 })]
  // a row's look: plain, shaded, a team's total, the grand total
  const rows = [{ font: 0, fill: 0, border: 1 }, { font: 0, fill: 4, border: 1 }, { font: 1, fill: 5, border: 1 }, { font: 6, fill: 6, border: 2 }]
  for (const r of rows) for (const v of VALUES) xfs.push(v === 'text' ? xf({ ...r, h: 'right', wrap: true, indent: 1 }) : v === 'mid' ? xf({ ...r, h: 'center', wrap: true }) : xf({ ...r, fmt: FMT[v], h: 'center', ltr: true }))
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<styleSheet xmlns="${MAIN}">`
    + '<numFmts count="3"><numFmt numFmtId="164" formatCode="dd.mm.yyyy"/><numFmt numFmtId="165" formatCode="&quot;₪&quot; #,##0"/><numFmt numFmtId="166" formatCode="&quot;₪&quot; #,##0.00"/></numFmts>'
    + `<fonts count="${fonts.length}">${fonts.join('')}</fonts><fills count="${fills.length}">${fills.join('')}</fills><borders count="${borders.length}">${borders.join('')}</borders>`
    + '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    + `<cellXfs count="${xfs.length}">${xfs.join('')}</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`
}

// ───────── cells and rows ─────────
const str = (ref: string, s: string, style: number) => `<c r="${ref}" s="${style}" t="inlineStr"><is><t xml:space="preserve">${xmlText(s)}</t></is></c>`
const num = (ref: string, n: number, style: number) => `<c r="${ref}" s="${style}"><v>${n}</v></c>`
const blank = (ref: string, style: number) => `<c r="${ref}" s="${style}"/>`
/** How many pages tall to fit a sheet to, or 0 to let it run as long as it is. The sheet's width is always fitted to
 *  the page. When that leaves only a sliver on the last page (the totals alone, a line or two), one page fewer is asked
 *  for: Excel then draws the whole sheet a little smaller (never under about seven eighths) and the totals stay with
 *  their rows. Worked out from the heights and widths written here: a character of the table's type is 6 points wide,
 *  and an A4 page inside these margins is 784 × 512 points lying down, 538 × 759 standing. */
function pagesTall(heights: number[], headAt: number, widths: number[], wide: boolean): number {
  const scale = Math.min(1, (wide ? 784 : 538) / (widths.reduce((a, x) => a + x, 0) * 6))
  const room = (wide ? 512 : 759) / scale
  let pages = 1, y = 0
  heights.forEach((h, i) => {
    if (y + h > room) { pages++; y = i > headAt ? heights[headAt] : 0 }   // the header row repeats on every page
    y += h
  })
  return pages > 1 && (y - heights[headAt]) / room <= 0.15 ? pages - 1 : 0
}
/** one line across the whole width: the text in the first cell, the look on all of them, and the merge */
function across(n: number, width: number, text: string, style: number, height: number, merges: string[]): string {
  const cells = [str(`A${n}`, text, style)]
  for (let i = 1; i < width; i++) cells.push(blank(`${colName(i)}${n}`, style))
  if (width > 1) merges.push(`A${n}:${colName(width - 1)}${n}`)
  return `<row r="${n}" ht="${height}" customHeight="1">${cells.join('')}</row>`
}
/** which look a column's values take: money with agorot only where some value has them; a whole "num" stays whole;
 *  words are centred where the column is one of short words (mid) */
function valueOf(type: CellType, cells: Cell[], mid: boolean): Value {
  if (type === 'money') return cells.some(c => c?.v != null && Math.round(Number(c.v)) % 100 !== 0) ? 'money2' : 'money'
  return type === 'int' ? 'int' : type === 'date' ? 'date' : type === 'num' ? 'num' : mid ? 'mid' : 'text'
}
const words = (v: Value) => v === 'text' || v === 'mid'
// How wide a text is drawn, in the width of a digit, which is what a column's width is counted in. The widths are
// Arial's own (a digit 1, a space half, each Hebrew letter its own: ו י ן under half, ש מ ת a digit and a quarter), so
// a row's height and a column's width are worked out from the text itself and not from its number of characters.
const HEB = [1.13, 1.08, 0.76, 1, 1.14, 0.47, 0.58, 1.18, 1.17, 0.47, 0.96, 0.94, 0.95, 1.22, 1.24, 0.47, 0.7, 1.18, 1.05, 1.12, 1.1, 0.91, 0.98, 1.06, 0.96, 1.31, 1.24]
function wide(s: string): number {
  let w = 0
  for (const ch of s) {
    const c = ch.codePointAt(0) ?? 0
    w += c >= 0x5d0 && c <= 0x5ea ? HEB[c - 0x5d0] : c >= 48 && c <= 57 ? 1 : ' .,:;\'!|·\u00a0'.includes(ch) ? 0.5 : '-()[]/"–'.includes(ch) ? 0.64 : c >= 97 && c <= 122 ? 0.9 : c >= 65 && c <= 90 ? 1.22 : ch === '₪' ? 1.53 : c < 0x20 || (c >= 0x200b && c <= 0x200f) ? 0 : 1.1
  }
  return w * 1.05
}
/** how wide a value is drawn, in digits */
function drawn(c: Cell | undefined, v: Value): number {
  if (!c || c.v == null) return 0
  if (v === 'date') return 10
  if (v === 'money' || v === 'money2') return Math.round(Math.abs(Number(c.v)) / 100).toLocaleString('en-US').length + (v === 'money2' ? 5 : 2.5) + (Number(c.v) < 0 ? 1 : 0)
  if (v === 'int' || v === 'num') return Number(c.v).toLocaleString('en-US', { maximumFractionDigits: 2 }).length
  return wide(cellText(c))
}
/** A column's width, in characters: what the report asked for, and never less than its values need on one line (text
 *  of a sentence or more keeps the report's width and wraps) or than the longest word of its header. */
function widthOf(col: Col, v: Value, cells: (Cell | undefined)[]): number {
  const longest = cells.reduce((a, c) => Math.max(a, drawn(c, v)), 0)
  const word = col.label.split(/\s+/).reduce((a, w) => Math.max(a, wide(w) * 1.08), 0)
  const need = v === 'text' && longest > 40 ? 0 : longest + (v === 'text' ? 4 : 3)
  return Math.ceil(Math.max(8, col.width, need, word + 3))
}
/** How many lines a text takes in a column of that width: the words are laid down one after another, as Excel wraps
 *  them. `inner` is what the cell's own margins take off the column (more where the text is set in from the side). */
function linesOf(text: string, width: number, inner = 2): number {
  const room = Math.max(width - inner, 4)
  let lines = 1, at = 0
  for (const w of text.split(/[ \n]+/).filter(Boolean)) {
    const len = wide(w)
    if (at > 0 && at + 0.5 + len > room) { lines++; at = 0 }
    if (len > room) { lines += Math.ceil(len / room) - 1; at = len % room } else at += (at > 0 ? 0.5 : 0) + len
  }
  return lines
}
function rowHeight(r: Row, kinds: Value[], widths: number[]): number {
  const lines = r.cells.reduce((a, c, i) => words(kinds[i]) && c.v != null ? Math.max(a, linesOf(cellText(c), widths[i], kinds[i] === 'mid' ? 1 : 2)) : a, 1)
  return (r.total === 'all' ? H.all : r.total === 'team' ? H.team : H.plain) + (lines - 1) * LEADING
}
function cellXml(ref: string, c: Cell, col: Value, row: 0 | 1 | 2 | 3): string {
  if (c.v == null) return blank(ref, styleOf(row, col === 'text' ? 'text' : 'mid'))
  // a cell can be of another kind than its column: a count in a totals row under a column of words stays a number
  const v: Value = !words(col) ? col : c.t === 'int' ? 'int' : c.t === 'num' ? 'num' : c.t === 'date' ? 'date'
    : c.t === 'money' ? (Math.round(Number(c.v)) % 100 !== 0 ? 'money2' : 'money') : col
  if (v === 'money' || v === 'money2') return num(ref, Number(c.v) / 100, styleOf(row, v))
  if (v === 'int' || v === 'num') return num(ref, Number(c.v), styleOf(row, v))
  if (v === 'date') return num(ref, dateSerial(String(c.v).slice(0, 10)), styleOf(row, 'date'))
  return str(ref, cellText(c), styleOf(row, v))
}

interface Built { xml: string; titles: number }
function sheetXml(m: Model, sec: Section, first: boolean): Built {
  const h = m.head, w = Math.max(sec.cols.length, 1), merges: string[] = [], rows: string[] = []
  const aligns = colAligns(sec)
  const kinds = sec.cols.map((c, i) => valueOf(c.type, sec.rows.map(r => r.cells[i]), aligns[i] === 'mid'))
  let widths = sec.cols.map((c, i) => widthOf(c, kinds[i], sec.rows.map(r => r.cells[i])))
  // a table of two or three narrow columns is opened up to a width the lines above it can be read in
  const natural = widths.reduce((a, x) => a + x, 0)
  if (natural > 0 && natural < MIN_WIDTH) widths = widths.map(x => Math.ceil(x * MIN_WIDTH / natural))
  const chars = widths.reduce((a, x) => a + x, 0) || MIN_WIDTH
  const title = sec.title ? `${h.title} · ${sec.title}` : h.title
  const filters = `${t('rep.h.filters')}: ${filterWords(h)}`, exported = t('rep.h.exported', { when: whenText(h.generated_at), by: h.by })
  const heights: number[] = []   // every row's height, in order: what the page set-up is worked out from
  const tall = (x: number) => { heights.push(x); return x }
  let n = 1
  rows.push(across(n++, w, h.club, S.band, tall(H.band), merges))
  rows.push(across(n++, w, title, S.title, tall(H.title + (linesOf(title, chars / TITLE_WIDE, 1) - 1) * 26), merges))
  rows.push(across(n++, w, filters, S.meta, tall(H.meta + (linesOf(filters, chars / SMALL_WIDE, 1) - 1) * 12.5), merges))
  rows.push(across(n++, w, exported, S.meta, tall(H.meta + (linesOf(exported, chars / SMALL_WIDE, 1) - 1) * 12.5), merges))
  if (m.summary.length) {
    // a figure never leaves its name: the spaces inside "name: figure" do not break, so the line wraps only between two
    // of them, and what is between them is a gap and nothing else (a dot would be left alone at the end of a line)
    const line = m.summary.map(s => `${s.label}: ${s.value}`.replace(/ /g, '\u00a0')).join('        ')
    rows.push(across(n++, w, line, S.summary, tall(H.summary + (linesOf(line, chars / 1.08) - 1) * LEADING), merges))
  }
  rows.push(`<row r="${n++}" ht="${tall(10)}" customHeight="1"/>`)
  const head = n
  const headLines = sec.cols.reduce((a, c, i) => Math.max(a, linesOf(c.label, widths[i] / 1.08, 1)), 1)
  rows.push(`<row r="${n++}" ht="${tall(H.head + (headLines - 1) * LEADING)}" customHeight="1">${sec.cols.map((c, i) => str(`${colName(i)}${head}`, c.label, aligns[i] === 'mid' ? S.head : S.headStart)).join('')}</row>`)
  if (!sec.rows.length) rows.push(across(n++, w, sec.empty ?? t('rep.empty'), styleOf(0, 'mid'), tall(H.team), merges))
  let plain = 0
  for (const r of sec.rows) {
    const look: 0 | 1 | 2 | 3 = r.total === 'all' ? 3 : r.total === 'team' ? 2 : (plain++ % 2 ? 1 : 0)
    rows.push(`<row r="${n}" ht="${tall(rowHeight(r, kinds, widths))}" customHeight="1">${r.cells.map((c, i) => cellXml(`${colName(i)}${n}`, c, kinds[i], look)).join('')}</row>`); n++
  }
  const cols = widths.map((x, i) => `<col min="${i + 1}" max="${i + 1}" width="${x}" customWidth="1"/>`).join('')
  const pane = `<pane ySplit="${head}" topLeftCell="A${head + 1}" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft" activeCell="A${head + 1}" sqref="A${head + 1}"/>`
  // The font's name closes the size before the text: without it Excel reads the digits that follow as part of the size
  // ("&8" and then "14.12.2026" is size 814), and prints the rest of the date across the whole page.
  const small = '&amp;8&amp;&quot;Arial,Regular&quot;'
  const foot = `&amp;C${small}${xmlText(`${t('rep.page')} &P ${t('rep.pageOf')} &N`)}&amp;R${small}${xmlText(`${h.club} · ${h.title}`.replace(/&/g, '&&'))}&amp;L${small}${xmlText(whenText(h.generated_at).replace(/&/g, '&&'))}`
  const xml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>'
    + `<dimension ref="A1:${colName(w - 1)}${n - 1}"/><sheetViews><sheetView showGridLines="0" rightToLeft="1"${first ? ' tabSelected="1"' : ''} workbookViewId="0">${pane}</sheetView></sheetViews>`
    + `<sheetFormatPr defaultRowHeight="22" customHeight="1"/>${cols ? `<cols>${cols}</cols>` : ''}<sheetData>${rows.join('')}</sheetData>`
    + (merges.length ? `<mergeCells count="${merges.length}">${merges.map(x => `<mergeCell ref="${x}"/>`).join('')}</mergeCells>` : '')
    + '<printOptions horizontalCentered="1"/><pageMargins left="0.4" right="0.4" top="0.5" bottom="0.65" header="0.3" footer="0.3"/>'
    + `<pageSetup paperSize="9" orientation="${m.wide ? 'landscape' : 'portrait'}" fitToWidth="1" fitToHeight="${pagesTall(heights, head - 1, widths, m.wide)}"/>`
    + `<headerFooter><oddFooter>${foot}</oddFooter></headerFooter></worksheet>`
  return { xml, titles: head }
}

function explainXml(m: Model): string {
  const merges: string[] = [], rows: string[] = []
  let n = 1
  const intro = t('rep.explainIntro')
  rows.push(across(n++, 2, m.head.club, S.band, H.band, merges))
  const title = `${m.head.title} · ${t('rep.explainSheet')}`
  rows.push(across(n++, 2, title, S.title, H.title + (linesOf(title, 122 / TITLE_WIDE, 1) - 1) * 26, merges))
  rows.push(across(n++, 2, intro, S.summary, H.summary + (linesOf(intro, 122 / 1.08) - 1) * LEADING, merges))
  rows.push(`<row r="${n++}" ht="10" customHeight="1"/>`)
  const head = n
  rows.push(`<row r="${n++}" ht="${H.head}" customHeight="1">${str(`A${head}`, t('rep.explainCol'), S.headStart)}${str(`B${head}`, t('rep.explainHow'), S.headStart)}</row>`)
  for (const x of m.explains) {
    const lines = Math.max(linesOf(x.col, 26 / 1.08), linesOf(x.text, 96))
    rows.push(`<row r="${n}" ht="${H.team + (lines - 1) * LEADING}" customHeight="1">${str(`A${n}`, x.col, S.explainName)}${str(`B${n}`, x.text, S.explain)}</row>`); n++
  }
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<worksheet xmlns="${MAIN}" xmlns:r="${REL}">`
    + '<sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>'
    + `<dimension ref="A1:B${n - 1}"/><sheetViews><sheetView showGridLines="0" rightToLeft="1" workbookViewId="0"><pane ySplit="${head}" topLeftCell="A${head + 1}" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft"/></sheetView></sheetViews>`
    + '<sheetFormatPr defaultRowHeight="22" customHeight="1"/><cols><col min="1" max="1" width="26" customWidth="1"/><col min="2" max="2" width="96" customWidth="1"/></cols>'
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
