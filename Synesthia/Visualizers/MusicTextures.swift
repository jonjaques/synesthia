import Accelerate
import Foundation
import Metal

/// What was to be heard in the last 32 beats, for shaders that show more than this moment: hills
/// that run off to the horizon, rings that grow, a disc with the song on it. And the waveform at
/// its full length, for whoever draws a line that gets close to the eye, and both of its channels.
///
/// The host keeps one and moves it on once a frame, whichever visualizer is on the canvas. So one
/// that comes in finds the music from before it came, and two that draw in the same frame see the
/// same.
///
/// **A row a sixteenth of a beat, and each is written once.** A shape that was made of a row
/// therefore keeps it for as long as it is in the picture. `bandAgo` in Shared.h finds the row for
/// any number of beats ago.
///
/// The rows go by the Count, except while it waits. Where only the Hits lead, the Count stops
/// short of a beat until the next one comes, for up to two seconds, and music goes on all the same.
/// So the past has beats of its own (`beats`), which go on at the tempo then.
///
/// The CPU writes while the GPU is still busy with the frames before, and there is no copy per
/// frame and nothing to wait for. `past` has twice as many rows as anybody may read, so the one
/// that is being written is never one that a frame on its way can ask for, and the waveforms take
/// turns. So does `stereo`. All of them are plain memory with a texture on top (`makeTexture` of a buffer),
/// because in a texture of its own the GPU is free to keep neighbors together.
final class MusicTextures {
    nonisolated static let rowsPerBeat = 16
    /// How far back a shader may ask, in beats.
    nonisolated static let reach = 32

    /// What may be read, and as many again.
    nonisolated static let rows = 2 * reach * rowsPerBeat
    private static let bands = AudioSnapshot.bandCount
    /// More than can be on their way to the display at once, which is three.
    private static let turns = 8

    /// One row for every sixteenth of a beat, 64 bands wide, in a circle. Below the last row is the
    /// first one again, so that halfway between the two there is something to read.
    let past: any MTLTexture
    private let pastBuffer: any MTLBuffer
    private let pastPitch: Int

    /// The newest 1,024 samples, from the oldest to the newest.
    var wave: any MTLTexture { waves[turn] }
    private let waves: [any MTLTexture]
    private let waveBuffer: any MTLBuffer
    private let wavePitch: Int
    private var turn = 0

    /// The newest 4,096 samples of the left channel in x and of the right one in y, from the oldest
    /// to the newest. They are `AudioSnapshot.stereo`.
    var stereo: any MTLTexture { stereos[turn] }
    private let stereos: [any MTLTexture]
    private let stereoBuffer: any MTLBuffer
    private let stereoPitch: Int

    /// How many beats it has taken in. To find out later how long ago this moment was, keep it, and
    /// subtract it from what it is then.
    private(set) var beats = 0.0
    /// The same for `bandAgo`, which counts in circles.
    var now: Float { Float(beats.truncatingRemainder(dividingBy: Double(2 * Self.reach))) }

    /// The Count of the last frame.
    private var count: Double?
    /// The row that was written last, and what is in it.
    private var newest = -1
    private var heard = [Float](repeating: 0, count: bands)

    init(device: any MTLDevice) throws {
        func pitch(_ width: Int, _ format: MTLPixelFormat = .r16Float) -> Int {
            let bytes = width * MemoryLayout<Float16>.stride * (format == .rg16Float ? 2 : 1)
            let alignment = device.minimumLinearTextureAlignment(for: format)
            return (bytes + alignment - 1) / alignment * alignment
        }
        func texture(
            _ buffer: any MTLBuffer, at offset: Int, _ width: Int, _ height: Int,
            _ format: MTLPixelFormat = .r16Float
        ) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            return buffer.makeTexture(
                descriptor: descriptor, offset: offset, bytesPerRow: pitch(width, format))
        }
        let (rows, samples, pairs) = (Self.rows + 1, AudioSnapshot.sampleCount, AudioSnapshot.stereoCount)
        pastPitch = pitch(Self.bands)
        wavePitch = pitch(samples)
        let stereoPitch = pitch(pairs, .rg16Float)
        // Metal hands out new memory with nothing but zeros in it, and zeros are silence.
        guard
            let pastBuffer = device.makeBuffer(length: pastPitch * rows, options: .storageModeShared),
            let waveBuffer = device.makeBuffer(length: wavePitch * Self.turns, options: .storageModeShared),
            let stereoBuffer = device.makeBuffer(
                length: stereoPitch * Self.turns, options: .storageModeShared),
            let past = texture(pastBuffer, at: 0, Self.bands, rows)
        else { throw VisualizerError.allocationFailed("Music textures") }
        let waves = (0..<Self.turns).compactMap { texture(waveBuffer, at: $0 * pitch(samples), samples, 1) }
        let stereos = (0..<Self.turns).compactMap {
            texture(stereoBuffer, at: $0 * stereoPitch, pairs, 1, .rg16Float)
        }
        guard waves.count == Self.turns, stereos.count == Self.turns else {
            throw VisualizerError.allocationFailed("Music textures")
        }
        (self.past, self.pastBuffer, self.waves, self.waveBuffer) = (past, pastBuffer, waves, waveBuffer)
        (self.stereos, self.stereoBuffer, self.stereoPitch) = (stereos, stereoBuffer, stereoPitch)
        past.label = "Past spectrum"
        for wave in waves { wave.label = "Waveform" }
        for stereo in stereos { stereo.label = "Both channels" }
    }

    /// Takes in what is heard at a moment, `passed` seconds after the last one. Once a frame, however
    /// many visualizers draw in it. `FrameComposer` does it, with the moment that the uniforms are made of.
    ///
    /// At 30 frames a second and 176 beats a minute some rows have no frame of their own. They lie
    /// on the way from the last one to this one. After more than a beat that would be a long smear
    /// of two moments: the window was hidden, and the Count went on. Then the past goes on where it
    /// was, as if nothing had been in between.
    func advance(to moment: SongMoment, hearing snapshot: AudioSnapshot, passed: Double) {
        turn = (turn + 1) % Self.turns
        write(snapshot.samples, to: waveBuffer, at: turn * wavePitch, count: AudioSnapshot.sampleCount)
        write(snapshot.stereo)

        let counted = moment.hasGrid ? count.map { moment.beats - $0 } : nil
        count = moment.beats
        let step = counted ?? passed / moment.period
        beats += (0...1).contains(step) ? step : 1 / Double(Self.rowsPerBeat)

        let row = Int(beats * Double(Self.rowsPerBeat))
        guard row > newest else { return }
        let before = heard
        heard = snapshot.bands
        for step in (newest + 1)...row {
            let share = Float(step - newest) / Float(row - newest)
            write(zip(before, heard).map { $0 + ($1 - $0) * share }, to: step)
        }
        newest = row
    }

    private func write(_ bands: [Float], to row: Int) {
        let index = row % Self.rows
        write(bands, to: pastBuffer, at: index * pastPitch, count: Self.bands)
        if index == 0 { write(bands, to: pastBuffer, at: Self.rows * pastPitch, count: Self.bands) }
    }

    /// Both channels of this frame. They are eight times as many samples as the waveform has, and too many for
    /// a loop in a Debug build.
    private func write(_ stereo: [SIMD2<Float>]) {
        let floats = stereo.withUnsafeBytes { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            return floats.repaired ?? Array(floats)
        }
        let texels = (stereoBuffer.contents() + turn * stereoPitch).assumingMemoryBound(to: Float16.self)
        var row = UnsafeMutableBufferPointer(start: texels, count: 2 * AudioSnapshot.stereoCount)
        guard floats.count == row.count else { return row.update(repeating: 0) }
        vDSP.convertElements(of: floats, to: &row)
    }

    /// Sound can have anything in it, and something that isn't a number would stay in the picture for
    /// 32 beats.
    private func write(_ values: [Float], to buffer: any MTLBuffer, at offset: Int, count: Int) {
        let texels = (buffer.contents() + offset).assumingMemoryBound(to: Float16.self)
        for index in 0..<count {
            let value = index < values.count ? values[index] : 0
            texels[index] = value.isFinite ? Float16(value) : 0
        }
    }
}
