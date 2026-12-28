import Foundation
import LyktaCore

nonisolated struct WidgetExample: Identifiable, Sendable {
    struct Route: Hashable {
        let id: String
    }

    static let widgetName = "example"

    let layout: WidgetLayout
    let families: [WidgetLayout.Family]
    private let file: ExampleFile

    var id: String { file.id }
    var title: String { file.title }
    var route: Route { Route(id: id) }

    @concurrent static func load(from folder: URL, at date: Date) async throws -> [WidgetExample] {
        try folder.examples { try WidgetExample(file: $0, at: date) }
    }

    private init(file: URL, at date: Date) throws {
        self.file = try ExampleFile(file)
        let widget = try WidgetLayout(json: self.file.layout(for: .widget, at: date).json)
        layout = widget
        families = WidgetLayout.Family.allCases.filter { widget.presentations[$0] != nil }
    }

    func request(at date: Date) -> JSONValue { file.request(at: date) }
}
