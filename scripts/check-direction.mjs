// Hadera Next is written right to left. A screen that says "left" or "right" breaks when the direction changes,
// so the build stops on a physical direction class. Use the logical ones: ps/pe, ms/me, start/end, text-start/text-end,
// border-s/border-e, rounded-s/rounded-e. A line that truly needs a physical side says so: // direction-ok
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { join } from 'node:path'

// matches "pl-4", "-mr-1", "sm:left-0", "text-right", "rounded-l-lg", "border-r"; not "place-items", "relative", "ml" inside a word
const PHYSICAL = /(?<![\w-])-?(?:(?:pl|pr|ml|mr)-[\w.[\]/-]+|(?:left|right)-[\w.[\]/-]+|text-(?:left|right)|(?:rounded|border)-[lr](?:-[\w.[\]/-]+)?|(?:scroll-)?(?:float|clear)-(?:left|right))(?![\w-])/
const found = []
const walk = dir => { for (const n of readdirSync(dir)) { const p = join(dir, n); statSync(p).isDirectory() ? walk(p) : /\.tsx?$/.test(n) && check(p) } }
function check(file) {
  readFileSync(file, 'utf8').split('\n').forEach((line, i) => {
    if (line.includes('direction-ok')) return
    for (const part of line.split(/[\s"'`{}()]+/)) { const cls = part.split(':').pop(); if (PHYSICAL.test(cls)) found.push(`${file}:${i + 1}  ${cls}`) }
  })
}
walk('src')
if (found.length) { console.error('Physical direction classes (use logical ones):\n' + found.join('\n')); process.exit(1) }
console.log('direction check: clean')
