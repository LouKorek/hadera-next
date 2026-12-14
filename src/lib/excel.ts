// A report as an Excel workbook (.xlsx), written in the browser with write-excel-file (MIT), loaded only when a report
// is exported. Every sheet is right to left, opens with a title block (club, report, filters, when and who), has a
// frozen bold header row, set column widths, real numbers (money in shekels with a ₪ format) and real dates shown
// dd.mm.yyyy, and the totals of the database in bold. The last sheet, "הסברים", says how every column is worked out.
import type { Cell, Model } from './reports'
import { cellText, filterWords, whenText } from './reports'
import { t } from '../i18n'

type XCell = { value?: string | number | Date; type?: StringConstructor | NumberConstructor | DateConstructor; format?: string; fontWeight?: 'bold'; fontSize?: number
  backgroundColor?: string; textColor?: string; wrap?: boolean; columnSpan?: number; height?: number; bottomBorderStyle?: 'thin' | 'medium'; topBorderStyle?: 'thin' | 'medium' } | null

export const MONEY_FORMAT = '"₪" #,##0.00'
export const DATE_FORMAT = 'dd.mm.yyyy'
export const INT_FORMAT = '#,##0'

/** a calendar date as Excel keeps it: the day itself, with no time and no time zone */
export function excelDate(iso: string): Date {
  const [y, m, d] = iso.slice(0, 10).split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d))
}
/** a sheet name Excel accepts: at most 31 characters, none of [ ] / \ : * ? */
export const sheetName = (s: string) => s.replace(/[[\]/\\:*?]/g, ' ').slice(0, 31).trim() || 'Sheet'

function cell(c: Cell, bold: boolean): XCell {
  const b = bold ? { fontWeight: 'bold' as const } : {}
  if (c.v == null) return bold ? { ...b, value: '', type: String } : null
  switch (c.t) {
    case 'money': return { ...b, value: Number(c.v) / 100, type: Number, format: MONEY_FORMAT }
    case 'int': return { ...b, value: Number(c.v), type: Number, format: INT_FORMAT }
    case 'num': return { ...b, value: Number(c.v), type: Number }
    case 'date': return { ...b, value: excelDate(String(c.v)), type: Date, format: DATE_FORMAT }
    case 'month': return { ...b, value: cellText(c), type: String }
    default: return { ...b, value: cellText(c), type: String }
  }
}

export async function reportWorkbook(m: Model): Promise<Blob> {
  const { default: writeXlsxFile } = await import('write-excel-file/browser')
  const h = m.head
  const block = (span: number): XCell[][] => [
    [{ value: h.club, type: String, fontWeight: 'bold', fontSize: 14, columnSpan: span }],
    [{ value: h.title, type: String, fontWeight: 'bold', fontSize: 13, columnSpan: span }],
    [{ value: `${t('rep.h.filters')}: ${filterWords(h)}`, type: String, columnSpan: span }],
    [{ value: t('rep.h.exported', { when: whenText(h.generated_at), by: h.by }), type: String, columnSpan: span }],
    ...m.summary.map(s => [{ value: `${s.label}: ${s.value}`, type: String, columnSpan: span } as XCell]),
    [],
  ]
  const sheets = m.sections.map(sec => {
    const top = block(Math.max(sec.cols.length, 1))
    const header: XCell[] = sec.cols.map(c => ({ value: c.label, type: String, fontWeight: 'bold', backgroundColor: '#EDEAE4', bottomBorderStyle: 'thin', wrap: true }))
    const body: XCell[][] = sec.rows.length
      ? sec.rows.map(r => r.cells.map(c => cell(c, !!r.total)))
      : [[{ value: sec.empty ?? t('rep.empty'), type: String, columnSpan: Math.max(sec.cols.length, 1) }]]
    return {
      sheet: sheetName(sec.name),
      data: [...top, header, ...body],
      columns: sec.cols.map(c => ({ width: c.width })),
      stickyRowsCount: top.length + 1,
      rightToLeft: true,
      orientation: m.wide ? 'landscape' as const : 'portrait' as const,
    }
  })
  const explains = {
    sheet: sheetName(t('rep.explainSheet')),
    data: [
      [{ value: h.title, type: String, fontWeight: 'bold', fontSize: 13, columnSpan: 2 }] as XCell[],
      [{ value: t('rep.explainIntro'), type: String, columnSpan: 2, wrap: true }] as XCell[],
      [] as XCell[],
      [{ value: t('rep.explainCol'), type: String, fontWeight: 'bold', backgroundColor: '#EDEAE4' }, { value: t('rep.explainHow'), type: String, fontWeight: 'bold', backgroundColor: '#EDEAE4' }] as XCell[],
      ...m.explains.map(x => [{ value: x.col, type: String, fontWeight: 'bold' }, { value: x.text, type: String, wrap: true }] as XCell[]),
    ],
    columns: [{ width: 22 }, { width: 100 }],
    stickyRowsCount: 4,
    rightToLeft: true,
  }
  // the library's own types are strict per sheet; the shapes above follow them
  return writeXlsxFile([...sheets, explains] as never).toBlob()
}

/** Hands a file to the browser to save, under the name given. */
export function saveFile(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url; a.download = name; a.rel = 'noopener'
  document.body.appendChild(a); a.click(); a.remove()
  window.setTimeout(() => URL.revokeObjectURL(url), 30000)
}
