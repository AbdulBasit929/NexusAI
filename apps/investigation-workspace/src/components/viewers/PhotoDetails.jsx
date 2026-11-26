import { lazy, Suspense, useMemo } from 'react'
import { photoDetails } from '../../lib/photoDetailsModel.js'

// The map is fetched only when a picture states a position.
const GeoMap = lazy(() => import('../GeoMap.jsx').then(m => ({ default: m.GeoMap })))

// The four things an analyst looks for first, always in the same places: camera, time, place, settings. A tile the file does not fill says so ("not stated"), because the absence of a detail is a fact of
// the file too. Everything on this panel is what the FILE states about itself: metadata is easily edited, copied from another picture or stripped, so the panel never says what happened.
const SLOTS = [
  { id: 'camera', label: 'Camera' },
  { id: 'taken', label: 'Taken' },
  { id: 'place', label: 'Place' },
  { id: 'settings', label: 'Settings' },
]

export function PhotoDetails({ detail }) {
  const model = useMemo(() => photoDetails(detail), [detail])
  if (!model) return null
  return (
    <section className="pd" aria-labelledby="pd-title">
      <div className="pd__head">
        <h3 className="pd__title" id="pd-title">Photo details</h3>
        <p className="pd__note">What the file states about itself. It is easily edited or removed: check it against the picture.</p>
      </div>
      {model.state === 'unread' ? <p className="pd__gap" role="note">The details inside this picture file have not been read yet.</p> : <Found model={model} />}
    </section>
  )
}

function Found({ model }) {
  const tiles = Object.fromEntries(model.tiles.map(tile => [tile.id, tile]))
  return (
    <>
      {model.facts ? <p className="pd__facts">{model.facts}</p> : null}
      {model.state === 'bare' ? (
        <p className="pd__gap" role="note">{model.reason === 'unreadable' ? 'The file could not be read as a picture, so it states nothing here.' : 'This file states no camera, time, place or settings: the details are absent or were stripped.'}</p>
      ) : (
        <div className="pd__tiles">
          {SLOTS.map(slot => {
            const tile = tiles[slot.id]
            return (
              <div key={slot.id} className={`pd__tile${tile ? '' : ' pd__tile--empty'}`}>
                <span className="pd__label">{slot.label}</span>
                <strong className="pd__main">{tile ? tile.main : 'not stated'}</strong>
                {tile?.sub ? <span className="pd__sub">{tile.sub}</span> : null}
              </div>
            )
          })}
        </div>
      )}
      {model.position ? (
        <figure className="pd__map">
          <Suspense fallback={<div className="pd__map-wait" role="status">Loading the map…</div>}>
            <GeoMap sites={[{ id: 'photo', lat: model.position.lat, lon: model.position.lon, radius: model.position.radius, label: 'Position stated by the file', value: 1 }]} height={200} noun="position stated by the picture file" label="Map of the position this picture file states" emptyNote="The file states no position." />
          </Suspense>
          <figcaption>The position the file states, with its stated error as a circle. Nothing checks it against the place in the picture.</figcaption>
        </figure>
      ) : null}
      {model.chips.length ? (
        <ul className="pd__chips" aria-label="Software and edit indicators the file states">
          {model.chips.map(chip => <li key={chip.id} className={`pd__chip pd__chip--${chip.tone}`} title={chip.title}>{chip.text}</li>)}
        </ul>
      ) : null}
      {model.more.length ? (
        <details className="pd__more">
          <summary>More from the file ({model.more.length})</summary>
          <dl>{model.more.map(row => <div key={row.label}><dt>{row.label}</dt><dd>{row.value}</dd></div>)}</dl>
        </details>
      ) : null}
      {model.notes.length ? (
        <div className="pd__notes" role="note">
          <strong>The reader noted</strong>
          <ul>{model.notes.map((note, index) => <li key={index}>{note}</li>)}</ul>
        </div>
      ) : null}
    </>
  )
}
