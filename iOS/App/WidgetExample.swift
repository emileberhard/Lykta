import Foundation
import LyktaCore

nonisolated struct WidgetExample: Identifiable, Sendable {
    static let widgetName = "example"

    let id: String
    let request: ExampleRequest
    let layout: WidgetLayout

    var families: [WidgetLayout.Family] {
        WidgetLayout.Family.allCases.filter { layout.presentations[$0] != nil }
    }

    @concurrent static func load(from folder: URL, at date: Date) async throws -> [WidgetExample] {
        try folder.examples { file in
            let request = try ExampleRequest(file: file)
            return WidgetExample(id: file.deletingPathExtension().lastPathComponent, request: request,
                                 layout: try WidgetLayout(json: request.layout(at: date, for: .widget)))
        }
    }
}
