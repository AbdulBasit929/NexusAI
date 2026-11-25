import { fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { VideoOverview } from './VideoOverview.jsx'

const data = {
  available: true,
  overview: { readable: true, duration_seconds: 600, width: 1280, height: 720, fps: 25, has_audio: false, motion_interval_count: 2, motion_covered_fraction: 0.1, shot_cut_count: 1 },
  motion_intervals: [{ start_seconds: 60, end_seconds: 90 }, { start_seconds: 300, end_seconds: 330 }],
  shot_cuts: [{ at_seconds: 200, score: 0.5 }],
  plate_coverage: { video_seconds: 600, frames_read: 120, frames_per_second_read: 0.2, reads_needed_for_a_plate: 2, stopped_at_time_budget: false },
}

describe('VideoOverview', () => {
  it('shows nothing for a video without an overview or a plate statement', () => {
    const { container } = render(<VideoOverview data={{ available: false, overview: null, plate_coverage: null }} />)
    expect(container).toBeEmptyDOMElement()
    expect(render(<VideoOverview data={null} />).container).toBeEmptyDOMElement()
  })

  it('shows the facts, the stretches and the coverage, and a click on a stretch goes to its start', () => {
    const onSeek = vi.fn()
    render(<VideoOverview data={data} time={61} onSeek={onSeek} />)
    expect(screen.getByRole('heading', { name: 'Video overview' })).toBeInTheDocument()
    expect(screen.getByText(/10 min .* 1280×720/)).toBeInTheDocument()
    expect(screen.getByText('The picture changes in 2 stretches, 10% of it.')).toBeInTheDocument()
    expect(screen.getByText('How much of this video the plate reader read')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'The picture changes from 5:00 to 5:30' }))
    expect(onSeek).toHaveBeenCalledWith(300)
    fireEvent.click(screen.getByRole('button', { name: '3:20' }))
    expect(onSeek).toHaveBeenCalledWith(200)
  })

  it('shows the plate coverage alone for a video the overview never saw', () => {
    render(<VideoOverview data={{ available: false, overview: null, motion_intervals: [], shot_cuts: [], plate_coverage: data.plate_coverage }} />)
    expect(screen.getByText('How much of this video the plate reader read')).toBeInTheDocument()
    expect(screen.queryByRole('group', { name: 'Where the picture changes' })).toBeNull()
  })
})
