import Foundation
@testable import LyktaCore

enum Readers016 {
    struct NotificationRequest: Decodable {
        struct Sender: Decodable, Equatable, Sendable {
            let id: Name
            let name: String
            let avatar: MediaID?
        }

        enum Sound: Equatable, Sendable, Decodable {
            case `default`
            case medium(MediaID)

            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let isOn = try? container.decode(Bool.self), isOn {
                    self = .default
                } else {
                    self = .medium(try container.decode(MediaID.self))
                }
            }
        }

        let sender: Sender
        let body: String
        let sound: Sound?
        let image: MediaID?
    }

    struct NotificationReport: Decodable, Equatable, Sendable {
        enum Style: Equatable, Sendable {
            case communication(Avatar)
            case plain
        }

        enum Avatar: String, Choice {
            case image, initials
        }

        enum Sound: String, Choice {
            case custom, `default`, none
        }

        let style: Style
        let sound: Sound

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            sound = try fields.required("sound")
            switch try fields.required("style") as String {
            case "communication":
                try fields.allowOnly(["style", "avatar", "sound"])
                style = .communication(try fields.required("avatar"))
            case "plain":
                try fields.allowOnly(["style", "sound"])
                style = .plain
            default:
                throw fields.invalid("must be communication or plain", at: "style")
            }
        }
    }
}
