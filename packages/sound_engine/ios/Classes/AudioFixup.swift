import AVFoundation

/// One-shot decode-and-re-encode fixup for a downloaded audio file, run once
/// after a plugin download lands and before it is ever played.
///
/// See `sound_engine.dart`'s "A second, unrelated concession" section for why
/// this exists. Confirmed by dumping a real download's box tree: YouTube's
/// downloaded AAC audio carries no edit list (`elst`) and no composition-time
/// hint (`cslg`) at all, so the codec's own standard encoder-priming samples
/// play as an audible gap at the start unless something that actually decodes
/// the audio removes them.
///
/// A raw passthrough remux cannot fix this — there is no edit list for one to
/// preserve or correct, so it would carry the same untrimmed samples through
/// unchanged. Transcoding through `AVAssetExportPresetAppleM4A` does fix it,
/// because that preset decodes to linear PCM and re-encodes rather than
/// copying compressed samples, and AVFoundation's own AAC decoder applies the
/// codec's standard priming discard by default whenever nothing in the
/// container contradicts it — which is exactly this file's situation.
enum AudioFixup {
  /// Reads the audio at `source`, re-encodes it to `destination` as m4a, and
  /// calls `completion` on an arbitrary queue with the destination path on
  /// success, or `nil` for "nothing to fix" (unreadable source, no audio
  /// track), or an `Error` when the export itself failed partway.
  ///
  /// Callers own `destination`: a leftover file there fails the export
  /// outright, so any stale file at that path is removed first.
  static func run(
    source: String,
    destination: String,
    completion: @escaping (String?, Error?) -> Void
  ) {
    let sourceURL = URL(fileURLWithPath: source)
    let destinationURL = URL(fileURLWithPath: destination)
    try? FileManager.default.removeItem(at: destinationURL)

    let asset = AVURLAsset(url: sourceURL)
    guard let exportSession = AVAssetExportSession(
      asset: asset,
      presetName: AVAssetExportPresetAppleM4A
    ) else {
      // No audio track this preset can transcode, or the asset itself is
      // unreadable — either way, not something to report as a failure.
      completion(nil, nil)
      return
    }

    exportSession.outputURL = destinationURL
    exportSession.outputFileType = .m4a

    exportSession.exportAsynchronously {
      switch exportSession.status {
      case .completed:
        completion(destination, nil)
      case .cancelled:
        completion(nil, nil)
      default:
        completion(nil, exportSession.error)
      }
    }
  }
}
