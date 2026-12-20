import Foundation
import AuthenticationServices
import CryptoKit
import UIKit
import Security

struct ConnectionConfig: Codable, Equatable {
    var brokerURL = ""
    var clientID = ""
    var scopes: [String] = []
    var recordTypes: [String] = []
    var autoSync = true
    var theme = "system"
    var brokerConsent = false
    var url: URL? {
        guard let u = URL(string: brokerURL), u.scheme == "https", u.host != nil,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              u.path.isEmpty || u.path == "/" else { return nil }; return u
    }
}

struct OAuthTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var scopes: [String]
}

actor TokenVault {
    static let shared = TokenVault()
    private var refreshTask: Task<OAuthTokens, Error>?
    func tokens() throws -> OAuthTokens? {
        guard let data = try SecureStore.read("oauth") else { return nil }
        return try JSONDecoder.dates.decode(OAuthTokens.self, from: data)
    }
    func save(_ tokens: OAuthTokens) throws { try SecureStore.write(JSONEncoder.pretty.encode(tokens), key: "oauth") }
    func clear() throws { try SecureStore.delete("oauth") }
    func access(config: ConnectionConfig, force: Bool = false) async throws -> String {
        guard let stored = try tokens() else { throw AppError.message("Подключите Huawei ID в настройках") }
        if !force && stored.expiresAt.timeIntervalSinceNow > 90 { return stored.accessToken }
        if let task = refreshTask { return try await task.value.accessToken }
        let task = Task<OAuthTokens, Error> {
            let result = try await Broker.request(config: config, path: "refresh", body: ["refresh_token": stored.refreshToken])
            let fresh = try Broker.tokens(result, previousRefresh: stored.refreshToken)
            try self.save(fresh); return fresh
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.accessToken
    }
}

enum Broker {
    static func request(config: ConnectionConfig, path: String, body: [String: String]? = nil) async throws -> JSONValue {
        guard config.brokerConsent, let base = config.url else { throw AppError.message("Укажите HTTPS-адрес своего OAuth-сервера и подтвердите передачу ему токенов") }
        guard let key = try SecureStore.read("pairing"), let text = String(data: key, encoding: .utf8), !text.isEmpty else {
            throw AppError.message("Добавьте ключ подключения своего OAuth-сервера")
        }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue("Bearer " + text, forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await Network.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.message("Нет ответа OAuth-сервера") }
        guard (200..<300).contains(http.statusCode) else {
            let errorJSON = try? JSONDecoder().decode(JSONValue.self, from: data)
            let code = errorJSON?["error"].text ?? "server_error"
            if code == "invalid_grant" { throw AppError.message("Авторизация истекла или отозвана. Подключите Huawei ID повторно") }
            throw AppError.message("OAuth-сервер: HTTP \(http.statusCode), \(code)")
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
    static func tokens(_ json: JSONValue, previousRefresh: String? = nil) throws -> OAuthTokens {
        guard let access = json["access_token"].text, !access.isEmpty,
              let refresh = json["refresh_token"].text ?? previousRefresh, !refresh.isEmpty,
              let seconds = json["expires_in"].double, seconds > 0 else { throw AppError.message("OAuth-сервер вернул неполные токены") }
        return OAuthTokens(accessToken: access, refreshToken: refresh, expiresAt: Date().addingTimeInterval(seconds),
            scopes: (json["scope"].text ?? "").split(separator: " ").map(String.init))
    }
}

@MainActor final class WebLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
    func signIn(config: ConnectionConfig) async throws -> OAuthTokens {
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw AppError.message("Не удалось создать защищённую сессию") }
        let verifier = Data(random).base64URLEncoded
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let setup = try await Broker.request(config: config, path: "session", body: ["challenge": challenge, "app_state": state])
        guard let rawURL = setup["authorize_url"].text, let url = URL(string: rawURL),
              url.scheme == "https", url.host == config.url?.host, url.port == config.url?.port,
              url.path == "/authorize", url.user == nil, url.password == nil else { throw AppError.message("Некорректный адрес авторизации") }
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "healthday") { url, error in
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: error ?? AppError.message("Вход отменён")) }
            }
            session.presentationContextProvider = self; session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() { self.session = nil; continuation.resume(throwing: AppError.message("Не удалось открыть вход Huawei ID")) }
        }
        defer { session = nil }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme == "healthday", callback.host == "oauth", item("state") == state else { throw AppError.message("Ответ авторизации не соответствует запросу") }
        guard let ticket = item("ticket"), item("error") == nil else { throw AppError.message("Huawei ID не предоставил разрешение") }
        let response = try await Broker.request(config: config, path: "token", body: ["ticket": ticket, "verifier": verifier])
        return try Broker.tokens(response)
    }
}
private extension Data {
    var base64URLEncoded: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}
