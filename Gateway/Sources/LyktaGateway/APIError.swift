import LyktaCore

struct APIError: Error, Encodable, Sendable {
    static let unauthorized = APIError(.unauthorized, "Send Authorization: Bearer <token>.")

    enum Code: String, Encodable, Sendable {
        case invalidRequest = "invalid_request"
        case invalidName = "invalid_name"
        case invalidLayout = "invalid_layout"
        case unsupportedEnvironment = "unsupported_environment"
        case unauthorized
        case registrationClosed = "registration_closed"
        case registrationRefused = "registration_refused"
        case notFound = "not_found"
        case conflict
        case deviceNotReady = "device_not_ready"
        case tooManyActivities = "too_many_activities"
        case tooManyParts = "too_many_parts"
        case tooManyWidgets = "too_many_widgets"
        case widgetDeleted = "widget_deleted"
        case payloadTooLarge = "payload_too_large"
        case appUpdateRequired = "app_update_required"
        case notificationsNotAllowed = "notifications_not_allowed"
        case notificationsNotSetUp = "notifications_not_set_up"
        case tooManyNotifications = "too_many_notifications"
        case unsupportedMedia = "unsupported_media"
        case renderUnavailable = "render_unavailable"
        case renderFailed = "render_failed"
        case `internal`

        var status: Int {
            switch self {
            case .invalidRequest, .invalidName, .invalidLayout, .unsupportedEnvironment: 400
            case .unauthorized: 401
            case .registrationClosed, .registrationRefused: 403
            case .notFound: 404
            case .widgetDeleted: 410
            case .tooManyParts, .tooManyWidgets, .deviceNotReady, .tooManyActivities, .conflict, .appUpdateRequired, .notificationsNotAllowed, .notificationsNotSetUp: 409
            case .payloadTooLarge: 413
            case .unsupportedMedia: 415
            case .tooManyNotifications: 429
            case .internal: 500
            case .renderFailed: 422
            case .renderUnavailable: 503
            }
        }
    }

    let code: Code
    let message: String
    var retryAfter: Int?

    init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case code = "error", message
    }
}

extension Layout.Requirement {
    var need: String { "\(path) uses \(feature), which needs Lykta \(version) or later" }
}
