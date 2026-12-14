// Writes the system's workbooks of the test fixture to a folder, for workbook_check.py (openpyxl and LibreOffice).
// Run: deno run --allow-read --allow-write scripts/tests/workbook_dump.ts /tmp/hn-workbooks
import { writeWorkbook } from '../../supabase/functions/_shared/xlsx_write.ts'
import type { WbContent } from '../../supabase/functions/_shared/workbooks.ts'
const out = Deno.args[0] ?? '/tmp/hn-workbooks'
await Deno.mkdir(out, { recursive: true })
const books: WbContent[] = JSON.parse(await Deno.readTextFile(new URL('../../supabase/functions/_shared/testdata/workbooks.json', import.meta.url)))
for (const [i, b] of books.entries()) await Deno.writeFile(`${out}/${i}-${b.kind}.xlsx`, writeWorkbook(b))
await Deno.writeTextFile(`${out}/contents.json`, JSON.stringify(books))
console.log(`${books.length} workbooks in ${out}`)
