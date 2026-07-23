import AVFoundation
import Foundation

// Remux (passthrough) or re-encode a movie through Apple's AVFoundation stack,
// so the output gets Apple's own sample tables (cslg/sgpd/csgm...).
let args = CommandLine.arguments
guard args.count >= 4 else {
    print("usage: applemux <in> <out> <preset: pass|hevc>"); exit(2)
}
let src = URL(fileURLWithPath: args[1])
let dst = URL(fileURLWithPath: args[2])
let preset = args[3] == "pass" ? AVAssetExportPresetPassthrough : AVAssetExportPresetHEVCHighestQuality
try? FileManager.default.removeItem(at: dst)

let asset = AVURLAsset(url: src)
guard let ex = AVAssetExportSession(asset: asset, presetName: preset) else {
    print("cannot create export session"); exit(1)
}
ex.outputURL = dst
ex.outputFileType = .mov
ex.shouldOptimizeForNetworkUse = false

let sem = DispatchSemaphore(value: 0)
ex.exportAsynchronously { sem.signal() }
sem.wait()
switch ex.status {
case .completed: print("OK")
case .failed:    print("FAILED: \(ex.error.map(String.init(describing:)) ?? "?")"); exit(1)
case .cancelled: print("CANCELLED"); exit(1)
default:         print("status \(ex.status.rawValue)"); exit(1)
}
