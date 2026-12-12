import Foundation

/// Reads the PCM samples of a WAV file while AVAudioRecorder is still writing it.
///
/// Echo's recorder writes 16 kHz mono 16-bit little-endian WAV. Live transcription sends the
/// same samples as they reach the file, so the local recording and the stream come from one
/// capture: nothing extra runs on the audio thread, and the file stays the complete copy for
/// fallback, retry and history.
///
/// The header's sizes are only final once the recorder closes the file, so the data chunk is
/// read up to the end of the file rather than to its stated size.
final class RecordingFileTailer {
  enum TailError: Error, Equatable {
    case notWAV
    /// Not 16 kHz mono 16-bit PCM, which is what the stream is declared as.
    case unsupportedFormat
  }

  let url: URL
  private var handle: FileHandle?
  private var dataOffset: UInt64?
  /// Bytes of sample data read so far.
  private(set) var bytesRead: UInt64 = 0

  init(url: URL) {
    self.url = url
  }

  deinit {
    try? handle?.close()
  }

  /// The rest of the samples once the recorder has closed the file. The header's data size
  /// is final by then, so anything after the data chunk (metadata) is not read as audio.
  func readRemaining() throws -> Data {
    var data = try readAvailable(limit: nil)
    if let handle, let dataOffset, dataOffset >= 8 {
      try handle.seek(toOffset: dataOffset - 4)
      if let sizeField = try handle.read(upToCount: 4), sizeField.count == 4 {
        let stated = UInt64(Self.littleEndian32(sizeField, at: 0))
        // A size of zero or 0xFFFFFFFF is a placeholder, not a final size.
        if stated > 0, stated != UInt64(UInt32.max), bytesRead > stated {
          let excess = Int(bytesRead - stated)
          data = data.dropLast(min(excess, data.count))
          bytesRead = stated
        }
      }
    }
    return Data(data)
  }

  /// Sample data that has reached the file since the last call, a whole number of samples.
  /// Empty while the header is still incomplete.
  func readAvailable() throws -> Data {
    try readAvailable(limit: nil)
  }

  private func readAvailable(limit: Int?) throws -> Data {
    if handle == nil {
      guard let opened = try? FileHandle(forReadingFrom: url) else { return Data() }
      handle = opened
    }
    guard let handle else { return Data() }
    if dataOffset == nil {
      dataOffset = try Self.locateSampleData(handle: handle)
      guard dataOffset != nil else { return Data() }
    }
    guard let dataOffset else { return Data() }

    let end = try handle.seekToEnd()
    let start = dataOffset + bytesRead
    guard end > start else { return Data() }
    // Whole 16-bit samples only; an odd trailing byte is read next time.
    let length = (end - start) & ~UInt64(1)
    guard length > 0 else { return Data() }
    try handle.seek(toOffset: start)
    let data = try handle.read(upToCount: Int(length)) ?? Data()
    let whole = data.prefix(data.count & ~1)
    bytesRead += UInt64(whole.count)
    return Data(whole)
  }

  /// Finds the first byte of sample data, or nil when the header is not all there yet.
  static func locateSampleData(handle: FileHandle) throws -> UInt64? {
    try handle.seek(toOffset: 0)
    let fileSize = try handle.seekToEnd()
    guard fileSize >= 12 else { return nil }
    try handle.seek(toOffset: 0)
    guard let riff = try handle.read(upToCount: 12), riff.count == 12 else { return nil }
    guard riff.prefix(4) == Data("RIFF".utf8), riff.subdata(in: 8..<12) == Data("WAVE".utf8) else {
      throw TailError.notWAV
    }

    var position: UInt64 = 12
    var sawFormat = false
    while position + 8 <= fileSize {
      try handle.seek(toOffset: position)
      guard let header = try handle.read(upToCount: 8), header.count == 8 else { return nil }
      let id = String(decoding: header.prefix(4), as: UTF8.self)
      let size = UInt64(littleEndian32(header, at: 4))
      let body = position + 8
      if id == "data" {
        guard sawFormat else { throw TailError.unsupportedFormat }
        return body
      }
      if id == "fmt " {
        guard body + 16 <= fileSize else { return nil }
        try handle.seek(toOffset: body)
        guard let format = try handle.read(upToCount: 16), format.count == 16 else { return nil }
        try validate(format: format)
        sawFormat = true
      }
      // Chunks are padded to an even length.
      position = body + size + (size & 1)
    }
    return nil
  }

  static func validate(format: Data) throws {
    let audioFormat = littleEndian16(format, at: 0)
    let channels = littleEndian16(format, at: 2)
    let sampleRate = littleEndian32(format, at: 4)
    let bitsPerSample = littleEndian16(format, at: 14)
    // 1 is PCM; 0xFFFE is WAVE_FORMAT_EXTENSIBLE, which can also carry PCM.
    guard audioFormat == 1 || audioFormat == 0xFFFE, channels == 1,
      sampleRate == UInt32(ScribeProtocol.sampleRate), bitsPerSample == 16
    else { throw TailError.unsupportedFormat }
  }

  private static func littleEndian16(_ data: Data, at offset: Int) -> UInt16 {
    let start = data.startIndex + offset
    return UInt16(data[start]) | UInt16(data[start + 1]) << 8
  }

  private static func littleEndian32(_ data: Data, at offset: Int) -> UInt32 {
    let start = data.startIndex + offset
    return (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[start + $1]) << (8 * UInt32($1)) }
  }
}
