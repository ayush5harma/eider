import Foundation

/// A decrypted IPA the bot delivered, on disk.
public struct FetchedIPA: Sendable, Equatable {
    public let ipa: URL
    /// The bot's own name for the file.
    public let fileName: String

    public init(ipa: URL, fileName: String) {
        self.ipa = ipa
        self.fileName = fileName
    }
}

public enum DecryptProgress: Sendable, Equatable {
    case sending
    /// Waiting on the bot, with the newest thing it said.
    case waiting(String?)
    case downloading(Double)
}

public enum DecryptRequestError: Error, Equatable, Sendable {
    /// The store lists a price, or none: Eider only asks for free apps.
    case notFree
    /// The bot answered that it will not or cannot do it, in its words.
    case refused(String)
    /// Nothing usable came in time; the bot's last words, if it said anything.
    case noAnswer(String?)
}

/// Asks a Telegram bot that decrypts App Store apps for one app and takes the
/// IPA it sends back. The bot does the decrypting on its own device and
/// account; Eider only sends the listing's address and downloads the answer.
public struct DecryptBot: Sendable {
    public static let username = "eeveedecrypterbot"

    let bridge: any TelegramBridge
    var chat = DecryptBot.username
    var pollEvery: Duration = .seconds(4)
    /// How long a request may sit in the bot's queue.
    var patience: Duration = .seconds(30 * 60)

    public init(bridge: any TelegramBridge) {
        self.bridge = bridge
    }

    public func fetch(_ listing: StoreListing, into directory: URL,
                      onProgress: @escaping @Sendable (DecryptProgress) -> Void) async throws -> FetchedIPA {
        guard listing.isFree else { throw DecryptRequestError.notFree }
        onProgress(.sending)
        let sent = try await bridge.send(listing.requestURL.absoluteString, to: chat)
        onProgress(.waiting(nil))

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: patience)
        var lastWords: String?
        while true {
            try Task.checkCancellation()
            let answers = try await bridge.messages(in: chat, last: 12).filter { $0.id > sent && !$0.isOutgoing }
            if let delivery = Self.delivery(in: answers, for: listing) {
                onProgress(.downloading(0))
                // The start is already announced; a bridge may report its own 0.
                let file = try await bridge.download(delivery, from: chat, into: directory) {
                    if $0 > 0 { onProgress(.downloading($0)) }
                }
                return try Self.keep(file, as: delivery.document?.name ?? file.lastPathComponent, in: directory)
            }
            if let words = answers.first(where: { !Self.statusLine($0.text).isEmpty }).map({ Self.statusLine($0.text) }) {
                if Self.isRefusal(words) { throw DecryptRequestError.refused(words) }
                if words != lastWords { onProgress(.waiting(words)) }
                lastWords = words
            }
            guard clock.now < deadline else { throw DecryptRequestError.noAnswer(lastWords) }
            try await Task.sleep(for: pollEvery)
        }
    }

    /// The message carrying the IPA: the newest `.ipa` document, preferring one
    /// named after this app when the bot sent several.
    static func delivery(in answers: [TelegramMessage], for listing: StoreListing) -> TelegramMessage? {
        let packages = answers.filter { $0.document?.name.lowercased().hasSuffix(".ipa") == true }
        let bundleID = listing.bundleID.lowercased()
        return packages.first { $0.document?.name.lowercased().contains(bundleID) == true } ?? packages.first
    }

    /// The bot's message as one short line for the status under the button.
    static func statusLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return String(line.prefix(160))
    }

    /// Whether the bot's words end the request; anything else keeps waiting,
    /// with the words on screen.
    static func isRefusal(_ words: String) -> Bool {
        let lower = words.lowercased()
        return refusals.contains { lower.contains($0) }
    }

    /// Measured 1 Dec 2026: an app the bot cannot get is answered at once with
    /// "The application for this identifier is unavailable in the supported
    /// regions or does not exist." The daily limit (3 apps that are not
    /// already cached, by the bot's own welcome text) was never reached while
    /// measuring, so "limit" is a guess at how that refusal reads.
    static let refusals = ["unavailable in the supported regions", "does not exist", "limit"]

    /// tdl saved the file as `<message id>_<name>`; keep it under the bot's
    /// own name, replacing an earlier fetch of the same file.
    static func keep(_ file: URL, as name: String, in directory: URL) throws -> FetchedIPA {
        let cleaned = TelegramTool.safeFileName(name)
        let final = directory.appendingPathComponent(cleaned.isEmpty ? file.lastPathComponent : cleaned)
        if final != file {
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: file, to: final)
        }
        return FetchedIPA(ipa: final, fileName: final.lastPathComponent)
    }
}
