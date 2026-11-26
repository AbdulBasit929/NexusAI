// What a picture file states about itself (programme step MF-2a), as the evidence page shows it. The worker stores one observation of contract forensics.image-metadata/v1 per picture
// (derived artifact; the evidence route already returns it), holding only what the FILE says: camera, capture time as written, position, software, edit history, IPTC and XMP text.
// Nothing here says what happened: metadata is easily edited and stripped, a time without a stated offset is a LOCAL time (never converted by guessing), and a position is the one the file states.

const KIND = 'forensics.image-metadata/v1'
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
const LOCAL = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?Z?$/

function text(value) { return typeof value === 'string' && value.trim() ? value.trim() : null }
function number(value) { return typeof value === 'number' && Number.isFinite(value) ? value : null }

// The newest completed observation of a picture, or null.
export function metadataObservation(detail) {
  const found = (detail?.derived_artifacts || []).filter(item => item?.artifact_type === KIND && (item.processing_status || 'completed') === 'completed' && item.metadata?.observation)
  found.sort((a, b) => String(b.created_at || '').localeCompare(String(a.created_at || '')))
  return found[0]?.metadata?.observation || null
}

// "2024-03-05T14:07:09.123" -> { date: "5 Mar 2024", time: "14:07:09.123", day: "2024-03-05", clock: "14:07" }; written as stated, no zone, no Date object (a Date would shift it).
export function statedTime(value) {
  const m = LOCAL.exec(String(value || ''))
  if (!m) return null
  const [, year, month, day, hour, minute, second, sub] = m
  const monthName = MONTHS[Number(month) - 1]
  if (!monthName) return null
  return { date: `${Number(day)} ${monthName} ${year}`, time: `${hour}:${minute}:${second}${sub ? `.${sub}` : ''}`, day: `${year}-${month}-${day}`, clock: `${hour}:${minute}`, short: `${Number(day)} ${monthName}` }
}

export function coordinateText(lat, lon) {
  if (number(lat) === null || number(lon) === null) return null
  return `${Math.abs(lat).toFixed(5)}° ${lat >= 0 ? 'N' : 'S'}, ${Math.abs(lon).toFixed(5)}° ${lon >= 0 ? 'E' : 'W'}`
}

function exposureText(seconds) {
  if (number(seconds) === null || seconds <= 0) return null
  return seconds < 1 ? `1/${Math.round(1 / seconds)} s` : `${Number(seconds.toFixed(1))} s`
}

// "Canon" + "Canon EOS 5D" -> "Canon EOS 5D"; "Apple" + "iPhone 13 Pro" -> "Apple iPhone 13 Pro"
function cameraName(make, model) {
  if (make && model) return model.toLowerCase().startsWith(make.toLowerCase()) ? model : `${make} ${model}`
  return model || make || null
}

const ORIENTATION = { 1: 'upright', 2: 'mirrored', 3: 'turned 180°', 4: 'mirrored, turned 180°', 5: 'mirrored, turned 90°', 6: 'turned 90° clockwise', 7: 'mirrored, turned 270°', 8: 'turned 270° clockwise' }

function bytesText(value) {
  const n = number(value)
  if (n === null) return null
  if (n >= 1048576) return `${(n / 1048576).toFixed(1)} MB`
  if (n >= 1024) return `${Math.round(n / 1024)} KB`
  return `${n} B`
}

// states: 'unread' (no observation: the picture was not read for its details), 'bare' (read, the file carries none), 'found'
export function photoDetails(detail) {
  if (!detail || String(detail.item?.modality || '').toLowerCase() !== 'image') return null
  const o = metadataObservation(detail)
  if (!o) return { state: 'unread' }
  const fields = o.metadata || {}
  const file = o.file || {}
  const indicators = o.indicators || {}
  const facts = [file.format, file.width && file.height ? `${file.width}×${file.height}` : null, bytesText(file.size_bytes)].filter(Boolean).join(' · ')
  const notes = Array.isArray(o.problems) ? o.problems.filter(text) : []
  if (o.readable === false) return { state: 'bare', reason: 'unreadable', facts, notes, tiles: [], chips: [], more: [], position: null }

  const tiles = []
  const camera = fields.camera || {}
  const name = cameraName(text(camera.make), text(camera.model))
  const lens = [text(camera.lens_make) && text(camera.lens_model)?.toLowerCase().startsWith(text(camera.lens_make).toLowerCase()) ? null : text(camera.lens_make), text(camera.lens_model)].filter(Boolean).join(' ')
  if (name || lens) tiles.push({ id: 'camera', label: 'Camera', main: name || lens, sub: name && lens ? lens : null })

  const original = fields.time?.original || {}
  const when = statedTime(original.local)
  if (when) {
    const utc = statedTime(original.utc)
    let sub = 'time zone not stated'
    if (text(original.offset)) sub = `UTC${original.offset}${utc ? ` · ${utc.day === when.day ? '' : `${utc.short}, `}${utc.clock} UTC` : ''}`
    tiles.push({ id: 'taken', label: 'Taken', main: `${when.date}, ${when.time}`, sub })
  }

  const gps = fields.gps || {}
  let position = null
  if (number(gps.latitude) !== null && number(gps.longitude) !== null) {
    const bits = [number(gps.horizontal_error_m) !== null ? `± ${Number(gps.horizontal_error_m.toFixed(1))} m` : null, number(gps.altitude_m) !== null ? `altitude ${Math.round(gps.altitude_m)} m` : null, text(gps.datum)].filter(Boolean)
    position = { lat: gps.latitude, lon: gps.longitude, radius: number(gps.horizontal_error_m) }
    tiles.push({ id: 'place', label: 'Place', main: coordinateText(gps.latitude, gps.longitude), sub: bits.length ? bits.join(' · ') : 'stated by the file' })
  }

  const exposure = fields.exposure || {}
  const first = [number(exposure.iso) !== null ? `ISO ${exposure.iso}` : null, number(exposure.f_number) !== null ? `f/${Number(exposure.f_number.toFixed(1))}` : null].filter(Boolean)
  const second = [exposureText(exposure.exposure_time_s), number(exposure.focal_length_mm) !== null ? `${Number(exposure.focal_length_mm.toFixed(1))} mm` : null, number(exposure.flash) !== null ? (exposure.flash % 2 === 1 ? 'flash fired' : null) : null].filter(Boolean)
  if (first.length || second.length) tiles.push({ id: 'settings', label: 'Settings', main: (first.length ? first : second).join(' · '), sub: first.length && second.length ? second.join(' · ') : null })

  const chips = []
  const software = [...new Set([text(fields.software?.exif), text(fields.software?.xmp_creator_tool), text(fields.software?.png)].filter(Boolean))]
  for (const name of software) chips.push({ id: `software-${name}`, tone: 'plain', text: `Software: ${name}`, title: 'Software or firmware named in the file. Camera firmware counts: it is not a sign of editing by itself.' })
  const history = Array.isArray(fields.xmp?.history_actions) ? fields.xmp.history_actions.filter(text) : []
  if (indicators.xmp_history_present && history.length) chips.push({ id: 'history', tone: 'notice', text: `Edit history: ${history.slice(0, 4).join(', ')}${history.length > 4 ? ` +${history.length - 4}` : ''}`, title: 'The XMP data of the file records these steps. The record is itself editable.' })
  if (indicators.edited_after_capture === true) chips.push({ id: 'edited', tone: 'notice', text: 'Saved after it was taken', title: 'The modification time the file states is later than its capture time. Both times are editable.' })
  if (indicators.gps_without_camera === true) chips.push({ id: 'nocamera', tone: 'notice', text: 'Position, but no camera named', title: 'A position with no camera maker or model: software can add a position.' })
  if (indicators.generator_text_present === true) chips.push({ id: 'generator', tone: 'notice', text: 'Image-generator text found', title: 'A text chunk of the kind that image generators write.' })

  const more = []
  const add = (label, value) => { const v = Array.isArray(value) ? value.filter(Boolean).join(', ') : text(value) || (number(value) !== null ? String(value) : null); if (v) more.push({ label, value: v }) }
  const digitized = statedTime(fields.time?.digitized?.local)
  const saved = statedTime(fields.time?.modified?.local)
  add('Digitised', digitized ? `${digitized.date}, ${digitized.time}` : null)
  add('Last saved', saved ? `${saved.date}, ${saved.time}` : null)
  add('Edited with', [...new Set((Array.isArray(fields.xmp?.history_software) ? fields.xmp.history_software : []).filter(text))])
  if (number(gps.direction_deg) !== null) add('Facing', `${Math.round(gps.direction_deg)}° from north`)
  const positionTime = statedTime(gps.timestamp_utc)
  add('Position fixed', positionTime ? `${positionTime.date}, ${positionTime.time} UTC` : null)
  add('Artist', fields.exif?.artist)
  add('Copyright', fields.exif?.copyright)
  add('Title', fields.xmp?.title)
  add('Creators', fields.xmp?.creators)
  add('Caption', fields.iptc?.caption)
  add('Keywords', fields.iptc?.keywords)
  add('Credit', fields.iptc?.credit)
  add('Place named', [text(fields.iptc?.city), text(fields.iptc?.country)])
  add('Colour profile', fields.icc?.description)
  add('Camera serial', fields.camera?.body_serial)
  add('Lens serial', fields.camera?.lens_serial)
  if (number(fields.orientation) !== null) add('Orientation', ORIENTATION[fields.orientation] || String(fields.orientation))
  if (number(fields.thumbnail?.width) !== null && number(fields.thumbnail?.height) !== null) add('Thumbnail', `${fields.thumbnail.width}×${fields.thumbnail.height}`)
  const pngKeys = Object.keys(fields.png?.text || {})
  if (pngKeys.length) add('Text chunks', pngKeys)
  if (number(file.frames) !== null && file.frames > 1) add('Images in the file', file.frames)

  const hasAny = tiles.length || chips.length || more.length || o.metadata_found
  return { state: hasAny ? 'found' : 'bare', reason: hasAny ? null : 'stripped', facts, notes, tiles, chips, more, position }
}
