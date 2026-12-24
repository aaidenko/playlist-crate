import CrateCore
import Foundation
import Network
import Security

final class SpotifyCallback {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.playlistcrate.spotify-callback")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 48731)
        listener = try NWListener(using: parameters)
    }

    func start(state: String, ready: @escaping () -> Void, result: @escaping (Result<String, Error>) -> Void) {
        listener.stateUpdateHandler = { status in
            switch status {
            case .ready: ready()
            case .failed: result(.failure(CrateError("Spotify sign-in could not open port 48731. Close other copies of Playlist Crate and try again.")))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: queue)
            receive(connection, request: Data(), state: state, result: result)
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, request: Data, state: String,
                         result: @escaping (Result<String, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] chunk, _, complete, error in
            guard let self, let chunk, error == nil else { connection.cancel(); return }
            let data = request + chunk
            guard data.count <= 16_384 else { connection.cancel(); return }
            let text = String(decoding: data, as: UTF8.self)
            guard let header = text.range(of: "\r\n\r\n") else {
                if complete { connection.cancel() }
                else { self.receive(connection, request: data, state: state, result: result) }
                return
            }
            let parts = text[..<header.lowerBound].components(separatedBy: "\r\n")[0].split(separator: " ")
            guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/callback?"),
                  let url = URLComponents(string: String(parts[1])), url.path == "/callback",
                  let parameters = url.queryItems, parameters.first(where: { $0.name == "state" })?.value == state
            else {
                self.reply(connection, status: "400 Bad Request", message: "This is not the current Spotify sign-in request.")
                return
            }
            guard let code = parameters.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                self.reply(connection, status: "200 OK", message: "Spotify sign-in was canceled. You can return to Playlist Crate.")
                self.stop()
                result(.failure(CrateError("Spotify sign-in was canceled.")))
                return
            }
            self.reply(connection, status: "200 OK", message: "Spotify sent the sign-in response. You can return to Playlist Crate.")
            self.stop()
            result(.success(code))
        }
    }

    private func reply(_ connection: NWConnection, status: String, message: String) {
        let body = "<!doctype html><meta charset=utf-8><title>Playlist Crate</title><p>\(message)</p>"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}

enum Secrets {
    private static let service = "app.playlistcrate"

    static func get(_ account: String) -> String? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func put(_ value: String, account: String) throws {
        let query = base(account)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CrateError("Could not remove the saved key from your Mac's Keychain.")
            }
            return
        }

        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CrateError("Could not save the key in your Mac's Keychain.") }
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}
