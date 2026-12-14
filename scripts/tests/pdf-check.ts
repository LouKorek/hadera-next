// Writes the print page of a report (the same HTML the app prints) for each JSON answer given; see pdf_check.py.
import { readFileSync, writeFileSync } from 'node:fs'
const g = globalThis as unknown as Record<string, unknown>
g.document = { styleSheets: [] }
g.location = { origin: 'http://127.0.0.1:4179' }
const { buildModel } = await import('../../src/lib/reports')
const { reportHtml } = await import('../../src/lib/reportPdf')
for (const f of process.argv.slice(2)) {
  const m = buildModel(JSON.parse(readFileSync(f, 'utf8')))
  // many rows, to see the header repeat on the next page
  for (let i = 0; i < 6; i++) m.sections[0].rows.unshift(...m.sections[0].rows.filter(r => !r.total))
  writeFileSync(f.replace(/\.json$/, '.html'), reportHtml(m))
  console.log('wrote', f.replace(/\.json$/, '.html'))
}
