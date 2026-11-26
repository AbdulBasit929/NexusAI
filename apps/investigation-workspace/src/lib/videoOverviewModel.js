// The video overview of a video (programme step MF-1): what the worker stored when the overview was on (the intervals in which the picture changes and the cuts between shots) and how much of the video the plate
// reader read. Every sentence here describes a measurement of the picture, never people or events; a missing overview is no overview (nothing is invented).

function seconds(value) {
  const n = Number(value)
  return Number.isFinite(n) ? n : null
}

export function clockText(total) {
  const n = seconds(total)
  if (n === null || n < 0) return '0:00'
  const h = Math.floor(n / 3600)
  const m = Math.floor((n % 3600) / 60)
  const s = Math.floor(n % 60)
  const pad = value => String(value).padStart(2, '0')
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`
}

function lengthText(total) {
  const n = seconds(total)
  if (n === null || n <= 0) return null
  if (n >= 3600) return `${Math.floor(n / 3600)} h ${Math.round((n % 3600) / 60)} min`
  if (n >= 90) return `${Math.round(n / 60)} min`
  return `${Math.round(n)} s`
}

// The facts of the file in one line, or the reason it could not be read.
export function overviewFacts(data) {
  const o = data && data.overview
  if (!o) return null
  if (o.readable === false) return o.unreadable_reason ? `The file could not be read: ${o.unreadable_reason}.` : 'The file could not be read.'
  const parts = []
  const length = lengthText(o.duration_seconds)
  if (length) parts.push(length)
  if (seconds(o.width) && seconds(o.height)) parts.push(`${o.width}×${o.height}`)
  if (seconds(o.fps)) parts.push(`${Number(o.fps).toFixed(Number(o.fps) % 1 ? 1 : 0)} frames a second`)
  if (o.has_audio === true) parts.push('with sound')
  if (o.has_audio === false) parts.push('no sound')
  return parts.join(' · ')
}

// How much of the video has anything moving, in a sentence.
export function motionSentence(data) {
  const o = data && data.overview
  if (!o || o.readable === false) return null
  const count = Number(o.motion_interval_count) || 0
  if (count === 0) return 'The picture does not change in any stretch of this video.'
  const share = seconds(o.motion_covered_fraction)
  const where = share === null ? '' : `, ${share >= 0.995 ? 'all of the video' : `${(share * 100).toFixed(share < 0.1 ? 1 : 0)}% of it`}`
  return `The picture changes in ${count} stretch${count === 1 ? '' : 'es'}${where}.`
}

// The segments of the strip: where each interval starts and how wide it is, as shares of the video (0 to 100). Nothing is drawn when the length is not known.
export function stripSegments(data, durationHint = 0) {
  const duration = seconds(data && data.overview && data.overview.duration_seconds) || seconds(durationHint) || 0
  if (!(duration > 0)) return []
  return ((data && data.motion_intervals) || []).map((interval, index) => {
    const start = Math.max(0, Number(interval.start_seconds) || 0)
    const end = Math.min(duration, Math.max(start, Number(interval.end_seconds) || start))
    return { id: `motion-${index}`, start, end, left: (start / duration) * 100, width: Math.max(0.4, ((end - start) / duration) * 100), label: `${clockText(start)} to ${clockText(end)}` }
  })
}

// Detections of the worker that follow each other by no more than this are one event: a real cut fires once or twice, a moving camera or passing lights fire again and again.
const SAME_EVENT_GAP_SECONDS = 0.45
const FAST_CHANGE_MIN_DETECTIONS = 3

// The marks of the strip. A run of three or more close detections is one stretch where the picture keeps changing fast ('fast', from its first to its last detection); one or two are a shot change ('cut', at the
// first). The stored detections are not changed: this only decides how they are shown.
export function cutMarks(data, durationHint = 0) {
  const duration = seconds(data && data.overview && data.overview.duration_seconds) || seconds(durationHint) || 0
  if (!(duration > 0)) return []
  // A cut the worker stored after it began merging close detections says how many it stands for (detections) and when the last fired (end_seconds); an older one stands for one detection.
  const entries = ((data && data.shot_cuts) || [])
    .map(cut => ({ at: Number(cut.at_seconds), end: Number(cut.end_seconds), count: Math.floor(Number(cut.detections)) }))
    .filter(entry => Number.isFinite(entry.at))
    .sort((a, b) => a.at - b.at)
  const runs = []
  for (const entry of entries) {
    const end = Number.isFinite(entry.end) && entry.end >= entry.at ? entry.end : entry.at
    const count = entry.count >= 1 ? entry.count : 1
    const last = runs[runs.length - 1]
    if (last && entry.at - last.end <= SAME_EVENT_GAP_SECONDS) {
      last.end = Math.max(last.end, end)
      last.count += count
    } else {
      runs.push({ start: entry.at, end, count })
    }
  }
  const share = value => Math.min(100, Math.max(0, (value / duration) * 100))
  return runs.map((run, index) => {
    const fast = run.count >= FAST_CHANGE_MIN_DETECTIONS
    const label = fast && run.end - run.start >= 1 ? `${clockText(run.start)} to ${clockText(run.end)}` : clockText(run.start)
    return { id: `cut-${index}`, kind: fast ? 'fast' : 'cut', at: run.start, end: run.end, count: run.count, left: share(run.start), width: fast ? Math.max(0.6, share(run.end) - share(run.start)) : 0, label }
  })
}

// What the plate reader read of this video: how far its answers reach. A plate that is not found may not have been looked for in the unread part.
export function plateCoverage(data) {
  const p = data && data.plate_coverage
  if (!p) return null
  const rate = seconds(p.frames_per_second_read)
  const sparse = rate !== null && rate < 2
  const sentences = []
  if (seconds(p.video_seconds) && seconds(p.frames_read) !== null) {
    sentences.push(`Plates were looked for in ${p.frames_read} frames of a ${lengthText(p.video_seconds) || 'video'}${rate !== null ? ` (${rate < 1 ? 'about one frame every ' + Math.round(1 / Math.max(rate, 0.001)) + ' seconds' : rate.toFixed(1) + ' frames a second'})` : ''}.`)
  }
  if (p.stopped_at_time_budget) sentences.push('The reading stopped when its time ran out, so part of the video was not looked at.')
  else if (sparse) sentences.push('The video was read sparsely: a plate in view for only a second or two may have been missed.')
  if (seconds(p.reads_needed_for_a_plate) !== null && Number(p.reads_needed_for_a_plate) < 3) sentences.push(`Because of that, ${p.reads_needed_for_a_plate} readings of the same plate were enough to count it.`)
  return { tone: p.stopped_at_time_budget ? 'caution' : sparse ? 'notice' : 'plain', sentences, note: p.coverage_note || '' }
}
