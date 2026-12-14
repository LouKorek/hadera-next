// Microsoft Graph, the parts without a network: addresses, the token request, what an answer means, and an item of the
// delta feed in the shape the database takes. No imports: the same file runs in the Edge Function and in its tests.
// Documentation followed (Microsoft Learn): client credentials grant (POST /{tenant}/oauth2/v2.0/token, scope
// https://graph.microsoft.com/.default); site by hostname and server-relative path (GET /sites/{host}:/{path});
// drives of a site (GET /sites/{id}/drives) and the default one (GET /sites/{id}/drive); an item by path
// (GET /drives/{id}/root:/{path}); delta (GET /drives/{id}/root/delta, @odata.nextLink / @odata.deltaLink, the deleted
// facet, no parentReference.path: track by id, 410 with a Location to start over); content (GET /drives/{id}/items/{id}/content,
// a 302 to a pre-authenticated address that takes no Authorization header); throttling (429 / 503 with Retry-After).

export const GRAPH = 'https://graph.microsoft.com/v1.0'
export const LOGIN = 'https://login.microsoftonline.com'
/** SharePoint asks scanning apps to say who they are (traffic decoration). No person, no address. */
export const USER_AGENT = 'NONISV|HapoelHaderaFC|HaderaNextSync/1.0'
/** Only what the sync uses of an item, to keep pages small. */
export const DELTA_SELECT = 'id,name,size,file,folder,parentReference,deleted,lastModifiedDateTime,eTag,root'

/** The three environment values of the Microsoft app. Missing ones are named in words (never a value). */
export const ENV_KEYS = { tenant: 'MS_TENANT_ID', client: 'MS_CLIENT_ID', secret: 'MS_CLIENT_SECRET' } as const
export type EnvName = keyof typeof ENV_KEYS
export function missingEnv(get: (k: string) => string | undefined): EnvName[] {
  return (Object.keys(ENV_KEYS) as EnvName[]).filter(k => !(get(ENV_KEYS[k]) ?? '').trim())
}

const seg = (p: string) => p.split('/').map(s => s.trim()).filter(Boolean).map(encodeURIComponent).join('/')

export function tokenUrl(tenant: string): string { return `${LOGIN}/${encodeURIComponent(tenant.trim())}/oauth2/v2.0/token` }
export function tokenBody(client: string, secret: string): URLSearchParams {
  return new URLSearchParams({ client_id: client.trim(), client_secret: secret, scope: 'https://graph.microsoft.com/.default', grant_type: 'client_credentials' })
}
/** The site: the root site of the host when the path is empty, else the site at that server-relative path. */
export function siteUrl(host: string, sitePath: string): string {
  const p = seg(sitePath)
  return `${GRAPH}/sites/${encodeURIComponent(host.trim())}${p ? ':/' + p : ''}?$select=id`
}
export function drivesUrl(siteId: string): string { return `${GRAPH}/sites/${encodeURIComponent(siteId)}/drives?$select=id,name` }
export function defaultDriveUrl(siteId: string): string { return `${GRAPH}/sites/${encodeURIComponent(siteId)}/drive?$select=id,name` }
export function folderUrl(driveId: string, folderPath: string): string {
  return `${GRAPH}/drives/${encodeURIComponent(driveId)}/root:/${seg(folderPath)}?$select=id,name,folder`
}
export function deltaStartUrl(driveId: string): string { return `${GRAPH}/drives/${encodeURIComponent(driveId)}/root/delta?$select=${DELTA_SELECT}` }
export function contentUrl(driveId: string, itemId: string): string { return `${GRAPH}/drives/${encodeURIComponent(driveId)}/items/${encodeURIComponent(itemId)}/content` }
/** A link from Graph (next, delta, Location of a 410) is followed with the token only if it is Graph's own. */
export function isGraphUrl(u: unknown): u is string {
  if (typeof u !== 'string') return false
  try { const x = new URL(u); return x.protocol === 'https:' && x.hostname === 'graph.microsoft.com' } catch { return false }
}

/** The library by its name (as the site shows it), else the site's default library when the name is "Documents". */
export function pickDrive(drives: { id?: unknown; name?: unknown }[], library: string): string | null {
  const want = library.trim().toLowerCase()
  const hit = drives.find(d => typeof d.name === 'string' && d.name.trim().toLowerCase() === want)
  return hit && typeof hit.id === 'string' ? hit.id : null
}

/** Retry-After: seconds, or an HTTP date. Milliseconds to wait; null when the header says nothing usable. */
export function retryAfterMs(h: string | null, now = Date.now()): number | null {
  if (!h) return null
  const n = Number(h.trim())
  if (Number.isFinite(n) && n >= 0) return Math.round(n * 1000)
  const d = Date.parse(h)
  return Number.isFinite(d) ? Math.max(0, d - now) : null
}

/** The code Microsoft gave, safe to keep: AADSTS + number from the sign-in service, error.code from Graph. Never a message. */
export function graphCode(body: unknown): string | null {
  if (!body || typeof body !== 'object') return null
  const b = body as Record<string, unknown>
  let c: unknown = null
  if (Array.isArray(b.error_codes) && b.error_codes.length) c = 'AADSTS' + String(b.error_codes[0])
  else if (b.error && typeof b.error === 'object') {
    const e = b.error as Record<string, unknown>
    c = typeof (e.innerError as Record<string, unknown> | undefined)?.code === 'string' && e.code === 'generalException' ? (e.innerError as Record<string, unknown>).code : e.code
  } else if (typeof b.error === 'string') c = b.error
  if (typeof c !== 'string') return null
  const s = c.replace(/[^A-Za-z0-9_.-]/g, '').slice(0, 80)
  return s || null
}

export type Stage = 'token' | 'site' | 'library' | 'folder' | 'delta' | 'content'
/** A failed answer to a short code the screen explains. */
export function errorFor(stage: Stage, status: number): string {
  if (stage === 'token') return status >= 500 ? 'err.sync_network' : 'err.sync_auth'
  if (status === 401) return 'err.sync_auth'
  if (status === 403) return 'err.sync_forbidden'
  if (status === 404) return stage === 'site' ? 'err.sync_site_not_found' : stage === 'library' ? 'err.sync_library_not_found' : stage === 'folder' ? 'err.sync_folder_not_found' : 'err.sync_graph'
  return 'err.sync_graph'
}

/** An item of the delta feed as the database takes it (sync_page). Names and sizes only; nothing of the content. */
export interface SyncItem { id: string; name?: string; parent_id?: string; folder: boolean; deleted: boolean; size?: number; modified?: string; hash?: string; etag?: string }
export function toItem(d: Record<string, unknown>): SyncItem | null {
  if (typeof d.id !== 'string' || !d.id) return null
  const parent = (d.parentReference as Record<string, unknown> | undefined)?.id
  const file = d.file as Record<string, unknown> | undefined
  const hashes = file?.hashes as Record<string, unknown> | undefined
  const deleted = d.deleted != null
  const it: SyncItem = { id: d.id, folder: d.folder != null || d.root != null, deleted }
  if (typeof d.name === 'string') it.name = d.name
  if (typeof parent === 'string') it.parent_id = parent
  if (typeof d.size === 'number' && !it.folder) it.size = d.size
  if (typeof d.lastModifiedDateTime === 'string' && !it.folder) it.modified = d.lastModifiedDateTime
  if (typeof hashes?.quickXorHash === 'string') it.hash = hashes.quickXorHash
  if (typeof d.eTag === 'string') it.etag = d.eTag
  return it
}

const MIME: Record<string, string> = { pdf: 'application/pdf', xls: 'application/vnd.ms-excel', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  xlsm: 'application/vnd.ms-excel.sheet.macroEnabled.12', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', doc: 'application/msword' }
/** The content type the manual load gives a file of this name. */
export function mimeOf(path: string): string { return MIME[path.split('.').pop()?.toLowerCase() ?? ''] ?? 'application/octet-stream' }
