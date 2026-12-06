import CoreAudio

/// Receives the captured set audio while a recording runs. Called on the audio capture thread
/// with the buffer exactly as it arrived (interleaved or one buffer per channel, Float32).
public protocol AudioRecordingSink: AnyObject, Sendable {
    func appendAudio(_ buffers: UnsafePointer<AudioBufferList>, frames: Int, format: AudioStreamBasicDescription)
}
