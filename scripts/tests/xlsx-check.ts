// Builds real workbooks from report answers of the local database (JSON files given as arguments) with the same code the
// app uses, and writes them next to each JSON as .xlsx. Bundled for Node by scripts/tests/xlsx-check.sh.
import { readFileSync, writeFileSync } from 'node:fs'
import { buildModel } from '../../src/lib/reports'
import { reportWorkbook } from '../../src/lib/excel'

for (const f of process.argv.slice(2)) {
  const m = buildModel(JSON.parse(readFileSync(f, 'utf8')))
  const blob = await reportWorkbook(m)
  writeFileSync(f.replace(/\.json$/, '.xlsx'), Buffer.from(await blob.arrayBuffer()))
  console.log('wrote', f.replace(/\.json$/, '.xlsx'), m.head.file_name)
}
