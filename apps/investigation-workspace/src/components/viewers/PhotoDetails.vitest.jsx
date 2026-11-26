import { render, screen, within } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { PhotoDetails } from './PhotoDetails.jsx'

vi.mock('../GeoMap.jsx', () => ({ GeoMap: ({ sites, noun }) => <div data-testid="map" data-noun={noun} data-sites={JSON.stringify(sites)} /> }))

const KIND = 'forensics.image-metadata/v1'
const detailOf = observation => ({ item: { modality: 'image' }, derived_artifacts: [{ artifact_type: KIND, processing_status: 'completed', created_at: '2026-11-26T08:50:17Z', metadata: { observation } }] })

const camera = {
  readable: true, metadata_found: true,
  file: { format: 'JPEG', frames: 1, width: 2425, height: 1457, size_bytes: 763158 },
  indicators: { software_stated: true, time_offset_missing: true },
  metadata: {
    camera: { make: 'NIKON CORPORATION', model: 'NIKON D5300' },
    exposure: { exposure_time_s: 0.0015625, f_number: 5.6, flash: 0, focal_length_mm: 55, iso: 320 },
    software: { exif: 'Ver.1.01' }, orientation: 1,
    time: { original: { local: '2018-04-15T17:20:49.60' } },
  },
  problems: [],
}

describe('PhotoDetails', () => {
  it('shows nothing for a file that is not a picture', () => {
    const { container } = render(<PhotoDetails detail={{ item: { modality: 'audio' }, derived_artifacts: [] }} />)
    expect(container).toBeEmptyDOMElement()
  })

  it('says plainly that a picture has not been read yet', () => {
    render(<PhotoDetails detail={{ item: { modality: 'image' }, derived_artifacts: [] }} />)
    expect(screen.getByRole('note')).toHaveTextContent('have not been read yet')
  })

  it('puts camera, time, place and settings in fixed tiles and says "not stated" for the place a file does not give', () => {
    render(<PhotoDetails detail={detailOf(camera)} />)
    const region = screen.getByRole('region', { name: 'Photo details' })
    expect(within(region).getByText('NIKON CORPORATION NIKON D5300')).toBeInTheDocument()
    expect(within(region).getByText('15 Apr 2018, 17:20:49.60')).toBeInTheDocument()
    expect(within(region).getByText('time zone not stated')).toBeInTheDocument()
    expect(within(region).getByText('ISO 320 · f/5.6')).toBeInTheDocument()
    expect(within(region).getByText('not stated')).toBeInTheDocument() // the place tile
    expect(screen.queryByTestId('map')).toBeNull()
    expect(within(region).getByText('Software: Ver.1.01')).toBeInTheDocument()
  })

  it('draws the position the file states on a map described as stated by the picture', async () => {
    const withPosition = { ...camera, metadata: { ...camera.metadata, gps: { latitude: 31.5204, longitude: 74.3587, horizontal_error_m: 4.7 } } }
    render(<PhotoDetails detail={detailOf(withPosition)} />)
    const map = await screen.findByTestId('map')
    expect(map).toHaveAttribute('data-noun', 'position stated by the picture file')
    expect(JSON.parse(map.getAttribute('data-sites'))).toEqual([expect.objectContaining({ lat: 31.5204, lon: 74.3587, radius: 4.7 })])
    expect(screen.getByText('31.52040° N, 74.35870° E')).toBeInTheDocument()
    expect(screen.getByText(/Nothing checks it against the place in the picture/)).toBeInTheDocument()
  })

  it('lists the rest of the file behind a disclosure and the reader notes as a note', () => {
    const rich = { ...camera, problems: ['XMP is not well-formed: junk'], metadata: { ...camera.metadata, iptc: { keywords: ['gate', 'dusk'] } } }
    const { container } = render(<PhotoDetails detail={detailOf(rich)} />)
    const more = container.querySelector('details.pd__more')
    expect(more).not.toBeNull()
    expect(within(more).getByText('Keywords')).toBeInTheDocument()
    expect(within(more).getByText('gate, dusk')).toBeInTheDocument()
    expect(screen.getByText('XMP is not well-formed: junk')).toBeInTheDocument()
  })

  it('says a stripped picture carries no details and an unreadable one cannot be read', () => {
    const stripped = { readable: true, metadata_found: false, file: { format: 'PNG', width: 10, height: 10, size_bytes: 120 }, metadata: { width: 10, height: 10 }, indicators: {}, problems: [] }
    const first = render(<PhotoDetails detail={detailOf(stripped)} />)
    expect(screen.getByRole('note')).toHaveTextContent('absent or were stripped')
    first.unmount()
    render(<PhotoDetails detail={detailOf({ readable: false, file: {}, metadata: {}, indicators: {}, problems: [] })} />)
    expect(screen.getByRole('note')).toHaveTextContent('could not be read as a picture')
  })
})
