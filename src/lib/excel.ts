// A report as an Excel workbook (.xlsx), ready to print: the writing itself is in reportXlsx.ts (the look, the page
// set-up and why it is written here and not by a library). This file hands the workbook to the browser.
import type { Model } from './reports'
import { reportXlsx } from './reportXlsx'

export { sheetName } from './reportXlsx'

export async function reportWorkbook(m: Model): Promise<Blob> {
  const b = reportXlsx(m)
  return new Blob([b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' })
}

/** Hands a file to the browser to save, under the name given. */
export function saveFile(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url; a.download = name; a.rel = 'noopener'
  document.body.appendChild(a); a.click(); a.remove()
  window.setTimeout(() => URL.revokeObjectURL(url), 30000)
}
