import { describe, expect, it } from 'vitest'
import { clockText, cutMarks, motionSentence, overviewFacts, plateCoverage, stripSegments } from './videoOverviewModel.js'

const data = {
  available: true,
  overview: { readable: true, duration_seconds: 5400, width: 1280, height: 720, fps: 25, has_audio: false, motion_interval_count: 2, motion_covered_seconds: 60, motion_covered_fraction: 0.0111, shot_cut_count: 1 },
  motion_intervals: [{ start_seconds: 10, end_seconds: 40 }, { start_seconds: 100, end_seconds: 130 }],
  shot_cuts: [{ at_seconds: 70, score: 0.61 }],
  plate_coverage: { video_seconds: 5400, frames_read: 300, frames_per_second_read: 0.056, reads_needed_for_a_plate: 2, stopped_at_time_budget: true, coverage_note: '300 of 300 planned frames were read' },
}

describe('video overview model', () => {
  it('writes the clock the way the player does', () => {
    expect(clockText(0)).toBe('0:00')
    expect(clockText(75)).toBe('1:15')
    expect(clockText(3725)).toBe('1:02:05')
    expect(clockText(undefined)).toBe('0:00')
  })

  it('states the facts of the file in a line, and the reason for a file that could not be read', () => {
    expect(overviewFacts(data)).toBe('1 h 30 min · 1280×720 · 25 frames a second · no sound')
    expect(overviewFacts({ available: true, overview: { readable: false, unreadable_reason: 'the file is empty (zero bytes)' } })).toBe('The file could not be read: the file is empty (zero bytes).')
    expect(overviewFacts({ available: false, overview: null })).toBeNull()
  })

  it('says how much of the video has anything moving, without inventing a stretch', () => {
    expect(motionSentence(data)).toBe('The picture changes in 2 stretches, 1.1% of it.')
    expect(motionSentence({ overview: { readable: true, motion_interval_count: 0 } })).toBe('The picture does not change in any stretch of this video.')
    expect(motionSentence({ overview: { readable: false } })).toBeNull()
  })

  it('places each interval and cut as a share of the length and draws nothing without a length', () => {
    const segments = stripSegments(data)
    expect(segments).toHaveLength(2)
    expect(segments[0].left).toBeCloseTo(10 / 54, 4)
    expect(segments[1].label).toBe('1:40 to 2:10')
    expect(cutMarks(data)[0]).toMatchObject({ at: 70, label: '1:10' })
    expect(stripSegments({ overview: null, motion_intervals: [{ start_seconds: 1, end_seconds: 2 }] })).toEqual([])
    expect(stripSegments({ overview: null, motion_intervals: [{ start_seconds: 1, end_seconds: 2 }] }, 100)).toHaveLength(1)
  })

  it('shows a run of close detections as one fast-changing stretch and one or two as a shot change (real footage fires again and again while the camera moves)', () => {
    const times = [1.12, 1.32, 1.52, 1.72, 2.72, 2.92, 3.12, 8.76, 8.96, 10.8, 12.4]
    const marks = cutMarks({ overview: { duration_seconds: 15 }, shot_cuts: times.map(at_seconds => ({ at_seconds })) })
    expect(marks.map(mark => [mark.kind, mark.label, mark.count])).toEqual([['fast', '0:01', 4], ['fast', '0:02', 3], ['cut', '0:08', 2], ['cut', '0:10', 1], ['cut', '0:12', 1]])
    const long = cutMarks({ overview: { duration_seconds: 40 }, shot_cuts: Array.from({ length: 30 }, (_, i) => ({ at_seconds: 14 + i * 0.2 })) })
    expect(long).toHaveLength(1)
    expect(long[0]).toMatchObject({ kind: 'fast', label: '0:14 to 0:19', count: 30 })
    expect(long[0].width).toBeGreaterThan(10)
    expect(cutMarks({ overview: { duration_seconds: 15 }, shot_cuts: [{ at_seconds: 9 }, { at_seconds: 3 }] }).map(mark => mark.at)).toEqual([3, 9])
  })

  it('trusts the detections a stored cut stands for, and still merges older single detections around it', () => {
    const stored = cutMarks({ overview: { duration_seconds: 40 }, shot_cuts: [{ at_seconds: 4.72, detections: 2, end_seconds: 5.12 }, { at_seconds: 14, detections: 27, end_seconds: 19.8 }, { at_seconds: 30 }] })
    expect(stored.map(mark => [mark.kind, mark.label, mark.count])).toEqual([['cut', '0:04', 2], ['fast', '0:14 to 0:19', 27], ['cut', '0:30', 1]])
    expect(stored[1].width).toBeGreaterThan(10)
    const mixed = cutMarks({ overview: { duration_seconds: 40 }, shot_cuts: [{ at_seconds: 14, detections: 2, end_seconds: 14.2 }, { at_seconds: 14.4 }] })
    expect(mixed).toHaveLength(1)
    expect(mixed[0]).toMatchObject({ kind: 'fast', count: 3 })
    expect(cutMarks({ overview: { duration_seconds: 40 }, shot_cuts: [{ at_seconds: 9, detections: 'x', end_seconds: 2 }] })[0]).toMatchObject({ kind: 'cut', count: 1, end: 9 })
  })

  it('says how far the plate answers reach, and what stopped the reading', () => {
    const coverage = plateCoverage(data)
    expect(coverage.tone).toBe('caution')
    expect(coverage.sentences.join(' ')).toContain('300 frames of a 1 h 30 min')
    expect(coverage.sentences.join(' ')).toContain('time ran out')
    expect(coverage.sentences.join(' ')).toContain('2 readings of the same plate were enough')
    expect(plateCoverage({ available: true })).toBeNull()
    expect(plateCoverage({ plate_coverage: { video_seconds: 20, frames_read: 80, frames_per_second_read: 4, reads_needed_for_a_plate: 3, stopped_at_time_budget: false } }).tone).toBe('plain')
  })
})
