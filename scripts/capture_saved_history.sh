#!/bin/bash
set -euo pipefail

# Run inside sane-sim-run after launching SaneSales on Settings.
xcrun swift - "${1:?simulator UDID}" "${2:?proof directory}" <<'SWIFT'
import Foundation
import Vision

let device = CommandLine.arguments[1]
let proof = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let frame = proof.appendingPathComponent("history-candidate.png")
let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate

// A cold Vision model can spend a minute compiling on the Mini.
DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
    print("Timed out waiting for Settings with one saved order. Last frame: \(frame.path)")
    exit(124)
}

while true {
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    capture.arguments = ["simctl", "io", device, "screenshot", frame.path]
    try capture.run()
    capture.waitUntilExit()
    guard capture.terminationStatus == 0 else { exit(1) }

    try VNImageRequestHandler(url: frame, options: [:]).perform([request])
    let lines = (request.results ?? []).compactMap {
        $0.topCandidates(1).first?.string.lowercased().filter { !$0.isWhitespace }
    }
    if lines.contains("settings"), lines.contains("savedordersonthisdevice(1)") {
        try FileManager.default.moveItem(at: frame, to: proof.appendingPathComponent("history.png"))
        print("Settings ready: Saved orders on this device (1)")
        break
    }
    Thread.sleep(forTimeInterval: 1)
}
SWIFT
