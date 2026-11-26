import { describe, expect, it } from 'vitest'
import { coordinateText, metadataObservation, photoDetails, statedTime } from './photoDetailsModel.js'

const KIND = 'forensics.image-metadata/v1'
const detailOf = (observation, extra = {}) => ({ item: { modality: 'image' }, derived_artifacts: [{ artifact_type: KIND, processing_status: 'completed', created_at: '2026-11-26T08:50:17Z', metadata: { observation } }], ...extra })

// the shape of a real camera picture as the worker stores it (a Nikon JPEG that states no time zone and no position)
const camera = {
  readable: true, metadata_found: true,
  file: { format: 'JPEG', frames: 1, width: 2425, height: 1457, size_bytes: 763158 },
  indicators: { edited_after_capture: false, generator_text_present: null, gps_without_camera: null, software_stated: true, time_offset_missing: true, xmp_history_present: false },
  metadata: {
    camera: { make: 'NIKON CORPORATION', model: 'NIKON D5300' },
    exposure: { exposure_time_s: 0.0015625, f_number: 5.6, flash: 0, focal_length_mm: 55, iso: 320 },
    orientation: 1, software: { exif: 'Ver.1.01' }, thumbnail: { width: 160, height: 96 }, width: 2425, height: 1457,
    time: { original: { local: '2018-04-15T17:20:49.60' }, digitized: { local: '2018-04-15T17:20:49.60' }, modified: { local: '2018-04-15T17:20:49.60' } },
  },
  problems: [], present: { exif: true, xmp: true, iptc: false, icc: false, png_text: false },
}

const full = {
  ...camera,
  indicators: { ...camera.indicators, edited_after_capture: true, xmp_history_present: true, time_offset_missing: false },
  metadata: {
    ...camera.metadata,
    camera: { make: 'Apple', model: 'iPhone 13 Pro', lens_model: 'iPhone 13 Pro back camera 5.7mm f/1.5' },
    time: { original: { local: '2024-03-05T23:50:09', offset: '+05:00', utc: '2024-03-05T18:50:09Z' }, modified: { local: '2024-03-06T09:15:00' } },
    gps: { latitude: 31.5204, longitude: 74.3587, altitude_m: 217.4, horizontal_error_m: 4.7, datum: 'WGS-84', direction_deg: 91.2, timestamp_utc: '2024-03-05T18:49:58Z' },
    software: { exif: '17.3', xmp_creator_tool: 'Adobe Photoshop 25.0' },
    xmp: { history_actions: ['saved', 'converted', 'saved'], history_software: ['Adobe Photoshop 25.0', 'Adobe Photoshop 25.0'], title: 'Gate', creators: ['A. Analyst'] },
    iptc: { caption: 'Gate at dusk', keywords: ['gate', 'dusk'], city: 'Lahore', country: 'Pakistan' },
    icc: { description: 'Display P3' }, exif: { artist: 'A. Analyst', copyright: 'Own work' }, orientation: 6,
  },
}

describe('photo details model', () => {
  it('reads the newest completed observation and nothing else', () => {
    const detail = { derived_artifacts: [
      { artifact_type: KIND, processing_status: 'completed', created_at: '2026-11-01T00:00:00Z', metadata: { observation: { marker: 'old' } } },
      { artifact_type: KIND, processing_status: 'completed', created_at: '2026-11-26T00:00:00Z', metadata: { observation: { marker: 'new' } } },
      { artifact_type: KIND, processing_status: 'superseded', created_at: '2026-11-27T00:00:00Z', metadata: { observation: { marker: 'superseded' } } },
      { artifact_type: 'forensics.video-overview/v1', processing_status: 'completed', created_at: '2026-11-28T00:00:00Z', metadata: { observation: { marker: 'other kind' } } },
    ] }
    expect(metadataObservation(detail).marker).toBe('new')
    expect(metadataObservation({ derived_artifacts: [] })).toBeNull()
    expect(metadataObservation(null)).toBeNull()
  })

  it('writes the time as the file states it, with no time-zone shift', () => {
    expect(statedTime('2018-04-15T17:20:49.60')).toMatchObject({ date: '15 Apr 2018', time: '17:20:49.60', day: '2018-04-15', clock: '17:20' })
    expect(statedTime('2024-03-05T23:50:09').time).toBe('23:50:09')
    expect(statedTime('2024-13-05T23:50:09')).toBeNull()
    expect(statedTime('yesterday')).toBeNull()
    expect(statedTime(undefined)).toBeNull()
  })

  it('writes a position in degrees with the hemisphere', () => {
    expect(coordinateText(31.5204, 74.3587)).toBe('31.52040° N, 74.35870° E')
    expect(coordinateText(-33.8688, -70.5)).toBe('33.86880° S, 70.50000° W')
    expect(coordinateText(null, 1)).toBeNull()
  })

  it('is nothing for a file that is not a picture, and "unread" for a picture the worker has not read', () => {
    expect(photoDetails({ item: { modality: 'audio' }, derived_artifacts: [] })).toBeNull()
    expect(photoDetails(null)).toBeNull()
    expect(photoDetails({ item: { modality: 'image' }, derived_artifacts: [] })).toEqual({ state: 'unread' })
  })

  it('shows what a camera picture states, and says the time zone is not stated', () => {
    const model = photoDetails(detailOf(camera))
    expect(model.state).toBe('found')
    expect(model.facts).toBe('JPEG · 2425×1457 · 745 KB')
    const byId = Object.fromEntries(model.tiles.map(tile => [tile.id, tile]))
    expect(byId.camera).toMatchObject({ main: 'NIKON CORPORATION NIKON D5300' })
    expect(byId.taken).toEqual({ id: 'taken', label: 'Taken', main: '15 Apr 2018, 17:20:49.60', sub: 'time zone not stated' })
    expect(byId.settings).toMatchObject({ main: 'ISO 320 · f/5.6', sub: '1/640 s · 55 mm' })
    expect(byId.place).toBeUndefined()
    expect(model.position).toBeNull()
    // firmware named in the file is shown plainly, never as a sign of editing
    expect(model.chips).toEqual([expect.objectContaining({ tone: 'plain', text: 'Software: Ver.1.01' })])
    expect(model.more.map(row => row.label)).toEqual(expect.arrayContaining(['Digitised', 'Last saved', 'Orientation', 'Thumbnail']))
  })

  it('does not repeat the make when the model already starts with it', () => {
    const model = photoDetails(detailOf({ ...camera, metadata: { ...camera.metadata, camera: { make: 'Canon', model: 'Canon EOS 5D' } } }))
    expect(model.tiles[0].main).toBe('Canon EOS 5D')
  })

  it('shows the stated offset and the UTC time only when the file states an offset', () => {
    const model = photoDetails(detailOf(full))
    const taken = model.tiles.find(tile => tile.id === 'taken')
    expect(taken.main).toBe('5 Mar 2024, 23:50:09')
    expect(taken.sub).toBe('UTC+05:00 · 18:50 UTC')
    // when the UTC time falls on another day than the stated local time, the day is written too
    const nextDay = photoDetails(detailOf({ ...full, metadata: { ...full.metadata, time: { original: { local: '2024-03-06T01:30:00', offset: '+05:00', utc: '2024-03-05T20:30:00Z' } } } }))
    expect(nextDay.tiles.find(tile => tile.id === 'taken').sub).toBe('UTC+05:00 · 5 Mar, 20:30 UTC')
  })

  it('shows the position the file states, its stated error and altitude, and hands the map a point with that radius', () => {
    const model = photoDetails(detailOf(full))
    const place = model.tiles.find(tile => tile.id === 'place')
    expect(place.main).toBe('31.52040° N, 74.35870° E')
    expect(place.sub).toBe('± 4.7 m · altitude 217 m · WGS-84')
    expect(model.position).toEqual({ lat: 31.5204, lon: 74.3587, radius: 4.7 })
    expect(model.more).toEqual(expect.arrayContaining([{ label: 'Facing', value: '91° from north' }]))
  })

  it('names the edit history and the software, and marks both as the file stating them', () => {
    const model = photoDetails(detailOf(full))
    const texts = model.chips.map(chip => chip.text)
    expect(texts).toEqual(expect.arrayContaining(['Software: 17.3', 'Software: Adobe Photoshop 25.0', 'Edit history: saved, converted, saved', 'Saved after it was taken']))
    expect(model.chips.find(chip => chip.id === 'history').tone).toBe('notice')
    expect(model.more).toEqual(expect.arrayContaining([{ label: 'Edited with', value: 'Adobe Photoshop 25.0' }, { label: 'Keywords', value: 'gate, dusk' }, { label: 'Place named', value: 'Lahore, Pakistan' }, { label: 'Orientation', value: 'turned 90° clockwise' }]))
  })

  it('says a picture is bare when the file carries no details, and that it could not be read when it is unreadable', () => {
    const bare = photoDetails(detailOf({ readable: true, metadata_found: false, file: { format: 'PNG', width: 10, height: 10, size_bytes: 120 }, metadata: { width: 10, height: 10 }, indicators: {}, problems: [], present: {} }))
    expect(bare).toMatchObject({ state: 'bare', reason: 'stripped', tiles: [], chips: [] })
    const unreadable = photoDetails(detailOf({ readable: false, file: {}, metadata: {}, indicators: {}, problems: ['not a picture format the reader knows'] }))
    expect(unreadable).toMatchObject({ state: 'bare', reason: 'unreadable', notes: ['not a picture format the reader knows'] })
  })

  it('keeps the problems of the reading as notes, and ignores numbers that are not numbers', () => {
    const model = photoDetails(detailOf({ ...camera, problems: ['XMP is not well-formed: junk'], metadata: { ...camera.metadata, exposure: { iso: 'abc', f_number: null, exposure_time_s: -1 }, gps: { latitude: 'x', longitude: 5 } } }))
    expect(model.notes).toEqual(['XMP is not well-formed: junk'])
    expect(model.tiles.find(tile => tile.id === 'settings')).toBeUndefined()
    expect(model.tiles.find(tile => tile.id === 'place')).toBeUndefined()
  })
})
