import { useMemo } from 'react'
import { clockText, cutMarks, motionSentence, overviewFacts, plateCoverage, stripSegments } from '../../lib/videoOverviewModel.js'

// The overview of a video, under the player: what the file is, where the picture changes (a strip over the length of the video; a click goes to that second), where the shot changes, and how much of the video
// the plate reader read. Measurements of the picture to check against the video: nothing here says what moved or who. Shown only when the worker stored an overview or the plate reader stated its coverage.
export function VideoOverview({ data, time = 0, onSeek, durationHint = 0 }) {
  const segments = useMemo(() => stripSegments(data, durationHint), [data, durationHint])
  const marks = useMemo(() => cutMarks(data, durationHint), [data, durationHint])
  const cuts = useMemo(() => marks.filter(mark => mark.kind === 'cut'), [marks])
  const fast = useMemo(() => marks.filter(mark => mark.kind === 'fast'), [marks])
  const facts = overviewFacts(data)
  const motion = motionSentence(data)
  const coverage = plateCoverage(data)
  if (!data || (!data.available && !coverage)) return null
  const duration = Number(data.overview && data.overview.duration_seconds) || Number(durationHint) || 0
  const playhead = duration > 0 ? Math.min(100, Math.max(0, (Number(time) / duration) * 100)) : null
  return (
    <section className="vo" aria-labelledby="vo-title">
      <div className="vo__head">
        <h3 className="vo__title" id="vo-title">Video overview</h3>
        <p className="vo__note">Measurements of the picture, to check against the video.</p>
      </div>
      {facts ? <p className="vo__facts">{facts}</p> : null}
      {data.available && segments.length ? (
        <div className="vo__strip" role="group" aria-label="Where the picture changes">
          {segments.map(segment => (
            <button key={segment.id} type="button" className="vo__seg" style={{ insetInlineStart: `${segment.left}%`, inlineSize: `${segment.width}%` }} aria-label={`The picture changes from ${segment.label}`} onClick={() => onSeek?.(segment.start)} />
          ))}
          {marks.map(mark => mark.kind === 'fast'
            ? <i key={mark.id} className="vo__fast" style={{ insetInlineStart: `${mark.left}%`, inlineSize: `${mark.width}%` }} title={`The picture keeps changing fast, ${mark.label}`} aria-hidden="true" />
            : <i key={mark.id} className="vo__cut" style={{ insetInlineStart: `${mark.left}%` }} title={`Shot change at ${mark.label}`} aria-hidden="true" />)}
          {playhead !== null ? <b className="vo__head-mark" style={{ insetInlineStart: `${playhead}%` }} aria-hidden="true" /> : null}
        </div>
      ) : null}
      {motion ? <p className="vo__line">{motion}</p> : null}
      {data.available && segments.length ? (
        <ol className="vo__list" aria-label="Stretches in which the picture changes">
          {segments.slice(0, 12).map(segment => (
            <li key={segment.id}><button type="button" onClick={() => onSeek?.(segment.start)}><time>{segment.label}</time></button></li>
          ))}
          {segments.length > 12 ? <li className="vo__more">and {segments.length - 12} more</li> : null}
        </ol>
      ) : null}
      {cuts.length ? <p className="vo__line">Shot changes at {cuts.slice(0, 10).map((cut, index) => (<span key={cut.id}>{index ? ', ' : ''}<button type="button" className="vo__link" onClick={() => onSeek?.(cut.at)}>{cut.label}</button></span>))}{cuts.length > 10 ? ` and ${cuts.length - 10} more` : ''}.</p> : null}
      {fast.length ? <p className="vo__line">The picture keeps changing fast (a moving camera or passing lights, for example) at {fast.slice(0, 6).map((mark, index) => (<span key={mark.id}>{index ? ', ' : ''}<button type="button" className="vo__link" onClick={() => onSeek?.(mark.at)}>{mark.label}</button></span>))}{fast.length > 6 ? ` and ${fast.length - 6} more` : ''}.</p> : null}
      {coverage ? (
        <div className={`vo__coverage vo__coverage--${coverage.tone}`} role="note">
          <strong>How much of this video the plate reader read</strong>
          {coverage.sentences.map((sentence, index) => <p key={index}>{sentence}</p>)}
        </div>
      ) : null}
    </section>
  )
}

export { clockText }
