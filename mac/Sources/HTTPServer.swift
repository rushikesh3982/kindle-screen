import Foundation
import Network

/// A tiny HTTP/1.1 server: one request per connection, handler may block (long-poll).
final class HTTPServer {
    struct Request {
        let method: String
        let path: String
        let query: [String: String]
    }

    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()

        func serialized() -> Data {
            let reason = [200: "OK", 204: "No Content", 403: "Forbidden", 404: "Not Found"][status] ?? "OK"
            var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
            for (k, v) in headers { head += "\(k): \(v)\r\n" }
            head += "\r\n"
            return Data(head.utf8) + body
        }
    }

    private let listener: NWListener
    private let work = DispatchQueue(label: "kindlescreen.http", attributes: .concurrent)
    private let handler: (Request) -> Response

    init(port: UInt16, handler: @escaping (Request) -> Response) throws {
        self.handler = handler
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.stateUpdateHandler = { state in
            if case .failed(let e) = state { NSLog("KindleScreen: server failed: \(e)") }
        }
        listener.start(queue: DispatchQueue(label: "kindlescreen.listener"))
    }

    func stop() { listener.cancel() }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: work)
        read(conn, Data())
    }

    private func read(_ conn: NWConnection, _ buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
                let response = self.handler(HTTPServer.parse(head))
                conn.send(content: response.serialized(), completion: .contentProcessed { _ in conn.cancel() })
            } else if done || error != nil || buf.count > 16384 {
                conn.cancel()
            } else {
                self.read(conn, buf)
            }
        }
    }

    private static func parse(_ head: String) -> Request {
        let first = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = first.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : ""
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Request(method: method, path: comps?.path ?? target, query: query)
    }
}
