import Foundation

// What the App Store section needs from a Telegram account: sign in once, send
// a message to a bot, read the chat, download a file from it. `TelegramTool`
// (tdl) is the real one; tests and snapshot runs use stand-ins.

/// A message in a Telegram chat, as far as Eider reads it.
public struct TelegramMessage: Sendable, Equatable, Identifiable {
    public struct Document: Sendable, Equatable {
        public let name: String
        /// 0 when Telegram did not say.
        public let bytes: Int64

        public init(name: String, bytes: Int64) {
            self.name = name
            self.bytes = bytes
        }
    }

    public let id: Int
    public let date: Date?
    public let text: String
    /// Sent by the signed-in account, not by the other side.
    public let isOutgoing: Bool
    public let document: Document?
    /// Links on the message's buttons, in order.
    public let buttonURLs: [URL]

    public init(id: Int, date: Date? = nil, text: String = "", isOutgoing: Bool = false,
                document: Document? = nil, buttonURLs: [URL] = []) {
        self.id = id
        self.date = date
        self.text = text
        self.isOutgoing = isOutgoing
        self.document = document
        self.buttonURLs = buttonURLs
    }
}

public enum TelegramSignInStep: Sendable, Equatable {
    case signedIn
    /// Telegram sent a login code to the account's other devices or by SMS.
    case needsCode
    /// The account has two-step verification: its password is next.
    case needsPassword
}

public enum TelegramError: Error, Equatable, Sendable {
    /// No saved sign-in, or Telegram ended it.
    case signedOut
    case badPhoneNumber
    case badCode
    case codeExpired
    case badPassword
    /// Telegram asked to wait this many seconds before trying again.
    case tooManyTries(seconds: Int?)
    /// The phone number has no Telegram account; Eider does not create one.
    case noAccount
    /// Another program holds the tool's store open.
    case busy
    case failed(String)
}

/// A sign-in that is waiting for the code or the password. The tool stays
/// running in between; `cancel` stops it.
public protocol TelegramSignInSession: Sendable {
    func submit(code: String) async throws -> TelegramSignInStep
    func submit(password: String) async throws -> TelegramSignInStep
    func cancel() async
}

public protocol TelegramBridge: Sendable {
    func isSignedIn() async throws -> Bool
    /// Starts a sign-in for `phone` (international format). Returns once
    /// Telegram has sent the code.
    func beginSignIn(phone: String) async throws -> any TelegramSignInSession
    /// Forgets the saved sign-in on this Mac.
    func signOut() async throws
    /// Sends `text` to `chat` (a username) and returns the id of the sent message.
    func send(_ text: String, to chat: String) async throws -> Int
    /// The newest `count` messages of `chat`, newest first.
    func messages(in chat: String, last count: Int) async throws -> [TelegramMessage]
    /// Downloads the document on `message` into `directory`; `progress` gets 0...1.
    func download(_ message: TelegramMessage, from chat: String, into directory: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> URL
}
