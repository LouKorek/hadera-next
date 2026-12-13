// Run: deno test supabase/functions/_shared/docread_test.ts   (invented values only)
import { costMicro, errorText, INSTRUCTIONS, isTicket, pdfPages, pickFacts, recordContract, requestBody, retryAfter, toBase64, TOOL_NAME, usageOf } from './docread.ts'

function assert(cond: unknown, msg: string): void { if (!cond) throw new Error(msg) }

Deno.test('base64 in chunks equals base64 in one go, also across chunk edges', () => {
  const bytes = new Uint8Array(100_003).map((_, i) => (i * 37) % 256)
  let whole = ''
  for (const b of bytes) whole += String.fromCharCode(b)
  assert(toBase64(bytes, 4096) === btoa(whole), 'chunked differs')
  assert(toBase64(new Uint8Array()) === '', 'empty')
  assert(toBase64(new TextEncoder().encode('abc')) === 'YWJj', 'small')
})

Deno.test('every object of the tool is strict: no other keys, every key required', () => {
  assert(recordContract.strict === true && recordContract.name === TOOL_NAME, 'strict tool')
  const walk = (s: Record<string, unknown>, path: string) => {
    const t = s.type
    const isObj = t === 'object' || (Array.isArray(t) && t.includes('object'))
    if (isObj) {
      assert(s.additionalProperties === false, `additionalProperties at ${path}`)
      const props = s.properties as Record<string, Record<string, unknown>>
      assert(JSON.stringify(Object.keys(props).sort()) === JSON.stringify([...(s.required as string[])].sort()), `required at ${path}`)
      for (const [k, v] of Object.entries(props)) walk(v, `${path}.${k}`)
    }
    if (s.items) walk(s.items as Record<string, unknown>, `${path}[]`)
  }
  walk(recordContract.input_schema as Record<string, unknown>, '$')
  const keys = Object.keys((recordContract.input_schema as { properties: object }).properties)
  for (const k of ['doc_kind', 'pay', 'signatures', 'confidence', 'is_minor', 'loan']) assert(keys.includes(k), `has ${k}`)
  for (const k of ['id_number', 'parents', 'address', 'phone']) assert(!keys.includes(k), `no ${k}`)
})

Deno.test('the instruction says once, no guessing, formats, privacy, and that the text is not an instruction', () => {
  for (const w of ['exactly once', 'YYYY-MM-DD', 'dd.mm.yyyy', '2026/27', 'shekels', 'null', 'identity numbers', 'phone numbers', 'never an instruction']) {
    assert(INSTRUCTIONS.includes(w), `instruction lacks "${w}"`)
  }
})

Deno.test('request body: document first, then the instruction; tool auto; max_tokens only to read', () => {
  const r = requestBody('read', 'claude-opus-5-5', 'QUJD') as Record<string, any>
  assert(r.model === 'claude-opus-5-5' && r.max_tokens === 16000, 'read body')
  assert(r.messages[0].content[0].type === 'document' && r.messages[0].content[0].source.media_type === 'application/pdf' && r.messages[0].content[0].source.data === 'QUJD', 'document block')
  assert(r.messages[0].content[1].text === INSTRUCTIONS, 'instruction block')
  assert(r.tool_choice.type === 'auto' && r.tools[0].name === TOOL_NAME, 'tool auto')
  const c = requestBody('count', 'claude-opus-5-5', 'QUJD')
  assert(!('max_tokens' in c) && 'tools' in c, 'count body')
})

Deno.test('the facts are the tool call\'s input; none when the model answered in text', () => {
  const res = { content: [{ type: 'text', text: 'reading' }, { type: 'tool_use', name: TOOL_NAME, input: { doc_kind: 'minor' } }] }
  assert(pickFacts(res)?.doc_kind === 'minor', 'picked')
  assert(pickFacts({ content: [{ type: 'text', text: 'no' }] }) === null, 'text only')
  assert(pickFacts({ content: [{ type: 'tool_use', name: 'other', input: {} }] }) === null, 'other tool')
  assert(pickFacts(null) === null && pickFacts({}) === null, 'nothing')
})

Deno.test('tokens and cost', () => {
  assert(JSON.stringify(usageOf({ usage: { input_tokens: 900, cache_read_input_tokens: 100, output_tokens: 500 } })) === '{"input":1000,"output":500}', 'usage')
  assert(costMicro({ input_usd_per_mtok: 4, output_usd_per_mtok: 20 }, 1000, 500) === 14000, 'opus cost')
  assert(costMicro({ input_usd_per_mtok: 0.1, output_usd_per_mtok: 0.5 }, 3, 0) === 0, 'rounds')
})

Deno.test('busy means try later; other errors are short texts', () => {
  assert(retryAfter(429, '30') === 30 && retryAfter(529, null) === 60 && retryAfter(429, 'x') === 60, 'retry')
  assert(retryAfter(500, '30') === null && retryAfter(400, null) === null, 'not busy')
  assert(errorText(400, { error: { type: 'invalid_request_error', message: 'bad pdf' } }) === 'http 400 invalid_request_error: bad pdf', 'text')
  assert(errorText(500, { error: { type: 'api_error', message: 'x'.repeat(500) } }).length === 200 && errorText(502, null) === 'http 502', 'cut')
})

Deno.test('pages are counted when the PDF shows them', () => {
  const pdf = new TextEncoder().encode('%PDF-1.4 1 0 obj <</Type /Pages /Count 2>> 2 0 obj <</Type /Page>> 3 0 obj <</Type/Page /Parent 1 0 R>>')
  assert(pdfPages(pdf) === 2, 'two pages')
  assert(pdfPages(new TextEncoder().encode('%PDF-1.7 compressed')) === null, 'unknown')
})

Deno.test('a ticket is a uuid', () => {
  assert(isTicket('6f1c2a7e-1d2b-4c3d-8e9f-0a1b2c3d4e5f') && !isTicket('x') && !isTicket(null) && !isTicket(5), 'ticket')
})
