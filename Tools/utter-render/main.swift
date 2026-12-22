// yapnip-render: draws every Hub page in light and dark from a synthetic fixture and writes PNGs, without
// launching Yapnip. Pages render at the default window, 1180 x 780 pt at 2x.
//
// Usage: yapnip-render <output folder> [--only home,insights,...] [--scale 2]
//   Names: the sections (home, insights, history, notetaker, dictionary, snippets, styles, scratchpad, settings);
//   history-empty; the proofs (proof-home-min, proof-home-empty, proof-insights-min, proof-insights-week,
//   proof-insights-long, proof-insights-pin, proof-insights-empty, proof-history-long, proof-history-oneword,
//   proof-history-min,
//   proof-history-search, proof-dictionary-{min,empty,search,problem,editor,import},
//   proof-snippets-{min,empty,search,dismissed,problem,editor,editor-new,sentence,import}, proof-styles-min,
//   proof-styles-norules, proof-scratchpad-min, proof-scratchpad-empty, proof-settings-general-min,
//   proof-settings-privacy-min, proof-settings-permissions-missing, proof-settings-models-nokey, proof-extras-min);
//   the Settings panes (settings-general, settings-shortcuts, settings-models, settings-notetaker, settings-privacy,
//   settings-permissions); note-editor, note-polish, pill-states, extras and components; the Notetaker's
//   proof-notetaker-*, meeting-* and card-* renders, named in Fixtures/NotetakerFixture.swift, MeetingFixture.swift
//   and CardsFixture.swift. A name with -light or -dark draws one appearance.

import AppKit
import SwiftUI
import UtterCore
import UtterUI

var output: String?
var only: Set<String>?
var scale: CGFloat = 2
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--only": only = arguments.next().map { Set($0.split(separator: ",").map(String.init)) }
    case "--scale": scale = arguments.next().flatMap(Double.init).map { CGFloat($0) } ?? 2
    case "-h", "--help":
        print("Usage: yapnip-render <output folder> [--only name,name] [--scale 2]")
        exit(0)
    default: output = argument
    }
}
guard let output else {
    FileHandle.standardError.write(Data("Usage: yapnip-render <output folder> [--only name,name] [--scale 2]\n".utf8))
    exit(2)
}

_ = NSApplication.shared
let outputURL = URL(fileURLWithPath: output, isDirectory: true)
try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
// The brand icon from the repository: Tools/utter-render/main.swift is two folders below the root.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let brandIcon = NSImage(contentsOf: root.appendingPathComponent("Assets/Brand/yapnip-icon-1024.png"))

let fixture = try RenderFixture()
defer { fixture.cleanUp() }
try await fixture.load()

var failures = 0
for job in await fixture.jobs() {
    for (scheme, suffix) in [(ColorScheme.light, "light"), (ColorScheme.dark, "dark")] {
        if let only, !only.contains(job.name), !only.contains("\(job.name)-\(suffix)") { continue }
        let content: AnyView
        if let section = job.section {
            content = AnyView(HubRenderWindow(selection: section, sidebar: job.sidebar, size: job.size) { job.view })
        } else {
            content = AnyView(job.view.environment(\.hubRenderMode, true).hubTheme())
        }
        let renderer = ImageRenderer(content: content
            .environment(\.colorScheme, scheme)
            .environment(\.hubBrandIcon, brandIcon)
            .frame(width: job.size.width, height: job.size.height))
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(job.size)
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("failed \(job.name)-\(suffix)")
            failures += 1
            continue
        }
        let url = outputURL.appendingPathComponent("\(job.name)-\(suffix).png")
        try png.write(to: url)
        print("wrote \(url.path) \(image.width)x\(image.height)")
    }
}
fixture.cleanUp()
exit(failures == 0 ? 0 : 1)
