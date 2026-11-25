export class WorkspaceConfigurationError extends Error {
  constructor(message, reference = 'CFG-AUTH') {
    super(message)
    this.name = 'WorkspaceConfigurationError'
    this.reference = reference
  }
}

function runtimeConfig() {
  return globalThis.window?.__INVESTIGATION_WORKSPACE_CONFIG__ || {}
}

// ONE CONNECTION MODE: the same-origin proxy.
//
//   The browser holds NO credential. Requests go to a same-origin path and a
//   proxy attaches the forensic API key server-side. Nothing sensitive reaches
//   the bundle, page source, localStorage or a browser devtools session.
function proxyBasePath(config) {
  const basePath = config.apiBaseUrl ?? '/api'
  if (typeof basePath !== 'string' || !basePath.startsWith('/') || basePath.startsWith('//')) {
    throw new WorkspaceConfigurationError('The analyst workspace requires a same-origin API proxy path.', 'CFG-PROXY')
  }
  return basePath.replace(/\/$/, '')
}

function requestContext(caseId) {
  const config = runtimeConfig()
  const tenantId = config.tenantId || 'default'
  const collectionId = config.collectionId || collectionIdForCase(caseId)
  const baseUrl = proxyBasePath(config)
  const headers = {
    'X-Forensic-Tenant-ID': tenantId,
    'X-Forensic-Collection-ID': collectionId,
    'X-Forensic-Actor-ID': config.actorId || 'investigation-workspace',
    'X-Forensic-Subject-ID': config.subjectId || config.actorId || 'investigation-workspace',
    // The API's authorized roles are `user`, `admin` and `agent-worker`
    // (auth_scope.go). A human analyst is a `user`. The previous default
    // `analyst` reads correctly in English and was rejected with 403 on every
    // request -- adapting the client is right here; widening the server's
    // accepted roles to match the UI's wording would be a security change.
    'X-Forensic-Actor-Role': config.actorRole || 'user',
  }
  return { config, baseUrl, tenantId, collectionId, headers }
}

// Absolute when a base URL is configured, same-origin relative when it is not.
function endpoint(baseUrl, path) {
  const origin = globalThis.location?.origin || 'http://localhost'
  return new URL(`${baseUrl || ''}${path}`, origin)
}

// For the conversation service (lib/conversationsApi.js): the same headers and the same proxy as every other call, and a function that makes the address of a path.
export function caseFetchContext(caseId) {
  const { baseUrl, headers } = requestContext(caseId)
  return { headers, url: path => endpoint(baseUrl, path) }
}

async function scopedGet(path, caseId, { signal, fetchImpl = globalThis.fetch, responseType = 'json' } = {}) {
  const { baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const url = endpoint(baseUrl, path)
  url.searchParams.set('tenant_id', tenantId)
  url.searchParams.set('collection_id', collectionId)
  const response = await fetchImpl(url, { signal, headers })
  if (!response.ok) {
    const error = new Error('The requested case evidence could not be opened.')
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  if (responseType === 'blob') return response.blob()
  if (responseType === 'text') return response.text()
  return response.json()
}

export function configuredCaseIds() {
  const config = runtimeConfig()
  const values = Array.isArray(config.caseIds) ? config.caseIds : [config.collectionId].filter(Boolean)
  return [...new Set(values.map(collectionIdForCase).filter(Boolean))]
}

export function getCaseOverview({ caseId, signal, fetchImpl }) {
  return scopedGet('/collections/status', caseId, { signal, fetchImpl })
}

// The response also carries extensive implementation metadata. Consumers must
// project only analyst-safe fields (curated labels, availability and suggested
// questions); adapters, operations and deployment attestations never belong on
// the analyst surface.
export function getQueryCapabilities({ caseId, signal, fetchImpl }) {
  return scopedGet('/query/capabilities', caseId, { signal, fetchImpl })
}

// One row of a statement or log file as the file itself has it: its own column names and values (not the stored record with its identifiers). The row hash of the link must be the stored row's own.
export function getSourceRow({ caseId, evidenceId, row, rowHash, signal, fetchImpl }) {
  const query = new URLSearchParams({ row: String(row) })
  if (rowHash) query.set('row_hash', rowHash)
  return scopedGet(`/evidence/${encodeURIComponent(evidenceId)}/source-row?${query}`, caseId, { signal, fetchImpl })
}

// The file as it was supplied, a page of rows at a time, under the file's own column names and in its own column order (api/forensic_records/evidence_file_rows.go).
export function getFileRows({ caseId, evidenceId, from, limit, signal, fetchImpl }) {
  const query = new URLSearchParams()
  if (from) query.set('from', String(from))
  if (limit) query.set('limit', String(limit))
  return scopedGet(`/evidence/${encodeURIComponent(evidenceId)}/file-rows?${query}`, caseId, { signal, fetchImpl })
}

// The records behind one line of an answer made of summaries (the contacts of a number, the links of a path, the counterparties of an account). The token is the one the answer carried.
export function getEvidenceLine({ caseId, token, line, signal, fetchImpl }) {
  return scopedGet(`/query/evidence-line?token=${encodeURIComponent(token)}&line=${encodeURIComponent(String(line))}`, caseId, { signal, fetchImpl })
}

// The language model's reading of an answer that is on the screen (decision D33). The answer carries a random token; the reading is asked for after the figure, so the figure never waits for it.
// The token is only ever the one the engine put in that answer.
export function getAnswerReading({ caseId, token, signal, fetchImpl }) {
  return scopedGet(`/query/reading?token=${encodeURIComponent(token)}`, caseId, { signal, fetchImpl })
}

// The connections and the places of a case, read from the analyst views by the API (api/forensic_records/analysis_views.go). `available: false` carries the reason the views
// cannot speak for this case (its records are not all in the typed tables); a page says so and draws nothing.
export function getConnections({ caseId, perSubject, signal, fetchImpl }) {
  return scopedGet(`/analysis/connections${perSubject ? `?per_subject=${Number(perSubject)}` : ''}`, caseId, { signal, fetchImpl })
}

export function getPlaces({ caseId, signal, fetchImpl }) {
  return scopedGet('/analysis/places', caseId, { signal, fetchImpl })
}

// How the Ask engine has done on this case over the last days, from its own audit rows (counts and times, never a question): GET /analysis/engine-health.
export function getEngineHealth({ caseId, days = 7, signal, fetchImpl }) {
  return scopedGet(`/analysis/engine-health?days=${Number(days) || 7}`, caseId, { signal, fetchImpl })
}

// What the typed records of this case hold and what to read before trusting an answer (files typed, exact repeats left out, event types, time basis, volumes): GET /analysis/typing-report.
export function getTypingReport({ caseId, signal, fetchImpl }) {
  return scopedGet('/analysis/typing-report', caseId, { signal, fetchImpl })
}

// The case record (decision D30): the name analysts gave each case and whether it is open, on hold or closed. GET /cases lists every case of the tenant, so it is sent
// without a collection header (a key bound to one collection still sees only that case); PATCH /cases/{id} changes the name, the status or both for one case.
export async function listCaseRecords({ signal, fetchImpl = globalThis.fetch } = {}) {
  const { baseUrl, tenantId, headers } = requestContext('')
  const { 'X-Forensic-Collection-ID': _omitted, ...tenantHeaders } = headers
  const url = endpoint(baseUrl, '/cases')
  url.searchParams.set('tenant_id', tenantId)
  const response = await fetchImpl(url, { signal, headers: tenantHeaders })
  if (!response.ok) {
    const error = new Error('The case names could not be read.')
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  return response.json()
}

export async function updateCaseRecord({ caseId, patch, signal, fetchImpl = globalThis.fetch }) {
  const { baseUrl, tenantId, headers } = requestContext(caseId)
  const id = collectionIdForCase(caseId)
  const url = endpoint(baseUrl, `/cases/${encodeURIComponent(id)}`)
  url.searchParams.set('tenant_id', tenantId)
  const response = await fetchImpl(url, {
    method: 'PATCH',
    signal,
    headers: { ...headers, 'X-Forensic-Collection-ID': id, 'Content-Type': 'application/json' },
    body: JSON.stringify(patch),
  })
  if (!response.ok) {
    // The service answers a refused change with a sentence (too long, unknown status); show it. Anything else is a plain failure.
    let message = 'The case name could not be saved. Nothing was changed.'
    if (response.status === 400) {
      try { message = (await response.json())?.error || message } catch { /* keep the plain sentence */ }
    }
    const error = new Error(message)
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  return response.json()
}

export function listEvidence({ caseId, filters = {}, signal, fetchImpl }) {
  const query = new URLSearchParams()
  if (filters.modality) query.set('modality', filters.modality)
  if (filters.detectedType) query.set('detected_type', filters.detectedType)
  if (filters.processingStatus) query.set('processing_status', filters.processingStatus)
  if (filters.q) query.set('q', filters.q)
  query.set('limit', String(filters.limit || 100))
  query.set('offset', String(Math.max(0, Number(filters.offset) || 0)))
  return scopedGet(`/evidence?${query}`, caseId, { signal, fetchImpl })
}

// `limit` is how many derived passages, runs and events the service returns (25 by default, 250 at most): a document read paragraph by paragraph needs all of its passages to be shown whole.
export function getEvidence({ caseId, evidenceId, limit, signal, fetchImpl }) {
  const query = new URLSearchParams({ include_records_preview: 'true' })
  if (limit) query.set('limit', String(limit))
  return scopedGet(`/evidence/${encodeURIComponent(evidenceId)}?${query}`, caseId, { signal, fetchImpl })
}

// The overview of one video (the picture's changing stretches, the shot cuts) and how much of it the plate reader read; { available: false } for a video without an overview.
export function getVideoOverview({ caseId, evidenceId, signal, fetchImpl }) {
  return scopedGet(`/evidence/${encodeURIComponent(evidenceId)}/video-overview`, caseId, { signal, fetchImpl })
}

export function getEvidenceContent({ caseId, evidenceId, signal, fetchImpl, responseType = 'blob' }) {
  return scopedGet(`/evidence/${encodeURIComponent(evidenceId)}/content`, caseId, { signal, fetchImpl, responseType })
}

export async function askCase({ caseId, query, recordType, signal, fetchImpl = globalThis.fetch }) {
  const { baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const response = await fetchImpl(endpoint(baseUrl, '/query/hybrid'), {
    method: 'POST',
    signal,
    headers: {
      ...headers,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ tenant_id: tenantId, collection_id: collectionId, query, ...(recordType ? { record_type: recordType } : {}) }),
  })
  const requestReference = response.headers.get('x-request-id') || response.headers.get('x-correlation-id') || `HTTP-${response.status}`
  if (!response.ok) {
    const error = new Error('The question could not be completed.')
    error.reference = requestReference
    error.status = response.status
    throw error
  }
  return response.json()
}

// A deterministic analytical template over a whole case, with no target and no language model in the path. Used for
// figures that are aggregates (for example activity per day), never for questions. The service caps a template call at
// 100 rows, so callers must treat a full page as possibly partial.
export async function runCaseTemplate({ caseId, template, limit = 100, signal, fetchImpl = globalThis.fetch }) {
  const { baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const response = await fetchImpl(endpoint(baseUrl, '/query/hybrid'), {
    method: 'POST',
    signal,
    headers: { ...headers, 'Content-Type': 'application/json' },
    // The platform's own corpus asks for a deterministic template as this canonical sentence, and the router keys its
    // early checks off the query text, so send it together with the explicit template and limit.
    body: JSON.stringify({ tenant_id: tenantId, collection_id: collectionId, query: `Run deterministic forensic query; template=${template}; limit=${limit}`, template, limit }),
  })
  if (!response.ok) {
    const error = new Error('The case figures could not be read.')
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  return response.json()
}

// Evidence intake. The backend exposes exactly one way in --
// POST /webhooks/records/upload, multipart, with `file` required and
// `collection_id` required -- and a collection comes into existence when its
// first file is accepted. There is no create-case endpoint and no case entity
// in the schema, so "creating a case" is naming a collection and adding its
// first evidence. Nothing here invents an endpoint that does not exist.
//
// XMLHttpRequest rather than fetch because fetch cannot report UPLOAD progress.
// The product forbids progress bars that do not reflect real progress, so the
// only bar shown is this one, which is the real byte count of the transfer.
// What happens AFTER the bytes land -- queueing, parsing, derivation -- has no
// honest percentage, and is reported as a STATE, never as a bar.
export function uploadEvidence({ caseId, file, sourceEntry, onProgress, signal, xhrImpl }) {
  const { config, baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const XHR = xhrImpl || globalThis.XMLHttpRequest
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      const error = new Error('The upload was cancelled.')
      error.name = 'AbortError'
      reject(error)
      return
    }
    const form = new globalThis.FormData()
    form.append('file', file)
    form.append('tenant_id', tenantId)
    form.append('collection_id', collectionId)
    form.append('case_id', collectionId)
    form.append('user_id', config.actorId || 'investigation-workspace')
    if (sourceEntry) form.append('source_entry', sourceEntry)

    const request = new XHR()
    const stopListening = () => signal?.removeEventListener?.('abort', abortRequest)
    const abortRequest = () => request.abort()
    request.open('POST', endpoint(baseUrl, '/webhooks/records/upload'))
    for (const [name, value] of Object.entries(headers)) request.setRequestHeader(name, value)
    // The authorised scope is taken FROM THE HEADERS; a body value may only
    // echo it, never widen it. This request sends `case_id` in the form, so
    // without this header `bindForensicScope` compares a non-empty supplied
    // case against an empty authorised one and refuses the upload with 403 --
    // which the analyst saw as "not authorized to add evidence to this case".
    // Sent only here, because this is the only request that supplies a case.
    request.setRequestHeader('X-Forensic-Case-ID', collectionId)
    request.upload.addEventListener('progress', event => {
      if (event.lengthComputable && onProgress) onProgress(event.loaded / event.total)
    })
    request.addEventListener('load', () => {
      stopListening()
      const reference = request.getResponseHeader('x-request-id') || `HTTP-${request.status}`
      if (request.status >= 200 && request.status < 300) {
        let body = {}
        try { body = JSON.parse(request.responseText || '{}') } catch { body = {} }
        resolve(body)
        return
      }
      // An intake refusal is a real answer the analyst must see, not a crash:
      // the file was too large, or the type is not accepted. Carry the
      // reference so it can be traced.
      const error = new Error(intakeRefusalMessage(request.status))
      error.reference = reference
      error.status = request.status
      reject(error)
    })
    request.addEventListener('error', () => {
      stopListening()
      const error = new Error('The upload did not reach the evidence service.')
      error.reference = 'NETWORK'
      reject(error)
    })
    request.addEventListener('abort', () => {
      stopListening()
      const error = new Error('The upload was cancelled.')
      error.name = 'AbortError'
      reject(error)
    })
    signal?.addEventListener?.('abort', abortRequest, { once: true })
    request.send(form)
  })
}

function intakeRefusalMessage(status) {
  if (status === 413) return 'That file is larger than this case accepts.'
  if (status === 400) return 'That file could not be accepted as evidence.'
  if (status === 401 || status === 403) return 'This workspace is not authorized to add evidence to this case.'
  return 'The evidence service could not accept that file.'
}

import { collectionIdForCase } from './caseScope.js'

// Image search over one case (module M1): photos by words, the copies of an image the case holds, and a reference image dropped in (exact and near copies, then similar images). With format=ask the service
// answers in the shape of an Ask answer, so the page shows it like any other answer. A file is sent as multipart and is not kept in the case.
export async function searchImages({ caseId, kind, evidenceId, text, topK, file, box, signal, fetchImpl = globalThis.fetch }) {
  const { baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const url = endpoint(baseUrl, '/images/search')
  url.searchParams.set('tenant_id', tenantId)
  url.searchParams.set('collection_id', collectionId)
  url.searchParams.set('format', 'ask')
  let init
  if (file) {
    const body = new FormData()
    body.append('image', file, file.name || 'reference-image')
    url.searchParams.set('kind', 'reference_upload')
    init = { method: 'POST', signal, headers, body }
  } else {
    url.searchParams.set('kind', kind)
    if (evidenceId) url.searchParams.set('evidence_id', evidenceId)
    if (box) url.searchParams.set('box', Array.isArray(box) ? box.join(',') : String(box)) // kind reference_region: a part drawn on a stored picture, as four fractions of it
    if (text) url.searchParams.set('q', text)
    if (topK) url.searchParams.set('top_k', String(topK))
    init = { method: 'GET', signal, headers }
  }
  const response = await fetchImpl(url, init)
  if (!response.ok) {
    const detail = await response.json().catch(() => ({}))
    const error = new Error(detail?.error || 'The image search could not be completed.')
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  return response.json()
}

// Known sets: the watch lists of pictures, hashes only (docs/data/image-known-sets-preregistration-20261124.md). The server routes exist only when FORENSIC_IMAGE_KNOWN_SETS is on: a 404 on a read means "not available here" and the page leaves the feature out.
async function knownSetsRequest(path, { caseId, method = 'GET', body, params = {}, signal, fetchImpl = globalThis.fetch }) {
  const { baseUrl, tenantId, collectionId, headers } = requestContext(caseId)
  const url = endpoint(baseUrl, path)
  url.searchParams.set('tenant_id', tenantId)
  url.searchParams.set('collection_id', collectionId)
  for (const [key, value] of Object.entries(params)) if (value !== undefined && value !== null && value !== '') url.searchParams.set(key, String(value))
  const init = { method, signal, headers: body ? { ...headers, 'Content-Type': 'application/json' } : headers }
  if (body) init.body = JSON.stringify(body)
  const response = await fetchImpl(url, init)
  if (response.status === 404 && method === 'GET') return null
  if (!response.ok) {
    const detail = await response.json().catch(() => ({}))
    const error = new Error(detail?.error || 'The known sets could not be reached.')
    error.reference = response.headers.get('x-request-id') || `HTTP-${response.status}`
    error.status = response.status
    throw error
  }
  return response.json()
}

// Which pictures of the case are flagged by an active set, with the coverage line; null when the server does not have known sets.
export const getKnownFlags = ({ caseId, sets, signal, fetchImpl }) => knownSetsRequest('/images/known', { caseId, params: { sets: Array.isArray(sets) ? sets.join(',') : sets }, signal, fetchImpl })
export const listKnownSets = ({ caseId, includeRetired, signal, fetchImpl }) => knownSetsRequest('/images/known-sets', { caseId, params: { include_retired: includeRetired ? '1' : '' }, signal, fetchImpl })
export const createKnownSet = ({ caseId, name, kind, description, signal, fetchImpl }) => knownSetsRequest('/images/known-sets', { caseId, method: 'POST', body: { name, kind, description: description || '' }, signal, fetchImpl })
// csv: a table of hashes as text; evidenceIds: stored pictures of the case whose hashes are copied (the pictures themselves are never stored in a set)
export const addKnownHashes = ({ caseId, setId, csv, evidenceIds, signal, fetchImpl }) => knownSetsRequest(`/images/known-sets/${encodeURIComponent(setId)}/hashes`, { caseId, method: 'POST', body: { ...(csv ? { csv } : {}), ...(evidenceIds?.length ? { evidence_ids: evidenceIds } : {}) }, signal, fetchImpl })
export const retireKnownSet = ({ caseId, setId, signal, fetchImpl }) => knownSetsRequest(`/images/known-sets/${encodeURIComponent(setId)}/retire`, { caseId, method: 'POST', signal, fetchImpl })
