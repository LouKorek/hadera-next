// A report as a PDF: a print page in Hebrew, right to left, in the app's font, with the club's crest and the title
// (colours are printed as they are, whatever the print window's "background graphics" box says),
// block, a table whose header repeats on every page, landscape for wide tables, and "עמוד X מתוך Y" at the foot of
// every page. Printed the same way as the contract documents (a hidden frame; the title is the file name offered).
import { printDocument } from './contractDocs'
import { cellText, colAligns, filterWords, isNumeric, whenText, type Model } from './reports'
import { t } from '../i18n'

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

/** The app's own font faces (Heebo), as the page already loaded them, so the print looks like the screen. */
function fontFaces(): string {
  const out: string[] = []
  for (const sheet of Array.from(document.styleSheets)) {
    let rules: CSSRuleList | null = null
    try { rules = sheet.cssRules } catch { continue }   // a sheet of another origin cannot be read
    for (const r of Array.from(rules ?? [])) if (r instanceof CSSFontFaceRule && /Heebo/i.test(r.style.getPropertyValue('font-family'))) out.push(r.cssText)
  }
  return out.join('\n')
}

export function reportHtml(m: Model): string {
  const h = m.head
  const foot = `${h.club} · ${h.title}`.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
  const css = `${fontFaces()}
@page{size:A4 ${m.wide ? 'landscape' : 'portrait'};margin:14mm 12mm 16mm 12mm;
  @bottom-center{content:"עמוד " counter(page) " מתוך " counter(pages);font-family:'Heebo Variable',Arial,sans-serif;font-size:8pt;color:#666}
  @bottom-right{content:"${foot}";font-family:'Heebo Variable',Arial,sans-serif;font-size:8pt;color:#666}}
*{box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}
html{direction:rtl}
body{font-family:'Heebo Variable','Arial Hebrew',Arial,sans-serif;font-size:9.5pt;color:#1b1b1f;margin:0}
header{display:flex;align-items:center;gap:12px;border-block-end:2.5px solid #C0181E;padding-block-end:8px;margin-block-end:10px}
header img{width:46px;height:46px}
header .club{font-weight:700;font-size:12pt}
header .title{font-weight:800;font-size:16pt;line-height:1.15}
header .meta{margin-inline-start:auto;text-align:end;font-size:8.5pt;color:#555;line-height:1.5}
.summary{display:flex;flex-wrap:wrap;gap:6px 18px;margin:0 0 10px;font-size:9pt;background:#F3F0EA;padding:6px 10px;border-radius:4px}
.summary b{font-weight:700}
h2{font-size:11pt;margin:14px 0 6px;break-after:avoid}
table{width:100%;border-collapse:collapse;font-size:8.6pt}
thead{display:table-header-group}
th{background:#1B1B1F;color:#fff;font-weight:700;text-align:start;padding:7px 6px;vertical-align:middle}
tbody tr:nth-child(even) td{background:#FAF8F5}
td{padding:5px 6px;border-block-end:1px solid #e3e0da;vertical-align:middle;text-align:start}
tr{break-inside:avoid}
tbody tr.team,tbody tr.all{break-before:avoid}
td.c,th.c{text-align:center}
td.n{white-space:nowrap;unicode-bidi:plaintext;font-variant-numeric:tabular-nums}
tbody tr.team td{font-weight:700;background:#F3F0EA}
tbody tr.all td{font-weight:800;background:#E4DFD6;border-block-start:1.5px solid #1B1B1F}
.empty{color:#666;font-size:9pt;margin:4px 0 8px}
.note{color:#666;font-size:8pt;margin-top:12px}`
  const table = m.sections.map(s => {
    // a column's header and its values sit the same way, as in the Excel file (colAligns)
    const at = colAligns(s).map(a => a === 'mid' ? 'c' : '')
    const head = `<tr>${s.cols.map((c, i) => `<th class="${at[i]}">${esc(c.label)}</th>`).join('')}</tr>`
    const body = s.rows.map(r => `<tr class="${r.total ?? ''}">${r.cells.map((c, i) => `<td class="${[at[i], isNumeric(c.t) || c.t === 'date' ? 'n' : ''].filter(Boolean).join(' ')}"><bdi>${esc(c.v == null ? '' : cellText(c))}</bdi></td>`).join('')}</tr>`).join('')
    return `${s.title ? `<h2>${esc(s.title)}</h2>` : ''}${s.rows.length ? `<table><thead>${head}</thead><tbody>${body}</tbody></table>` : `<p class="empty">${esc(s.empty ?? t('rep.empty'))}</p>`}`
  }).join('')
  return `<!DOCTYPE html><html lang="he" dir="rtl"><head><meta charset="utf-8"><base href="${location.origin}/"><title>${esc(h.file_name)}</title><style>${css}</style></head><body>
<header><img src="/brand/logo.png" alt=""><div><div class="club">${esc(h.club)}</div><div class="title">${esc(h.title)}</div></div>
<div class="meta">${esc(filterWords(h))}<br>${esc(t('rep.h.exported', { when: whenText(h.generated_at), by: h.by }))}</div></header>
<div class="summary">${m.summary.map(x => `<span>${esc(x.label)}: <b><bdi>${esc(x.value)}</bdi></b></span>`).join('')}</div>
${table}
<p class="note">${esc(t('rep.pdfNote'))}</p>
</body></html>`
}

export function printReport(m: Model) { printDocument(reportHtml(m), m.head.file_name) }
