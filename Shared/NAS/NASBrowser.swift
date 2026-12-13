// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Network
import Observation
import dnssd

/// The SMB servers advertising themselves on the local network, for choosing a NAS without
/// typing its address. Not every NAS advertises (Windows doesn't), so a manual address is
/// still needed alongside.
@Observable
final class NASBrowser {
    struct Server: Identifiable, Hashable, Sendable {
        /// The Bonjour service name, e.g. `DiskStation`.
        let name: String
        /// A DNS name to connect to, e.g. `DiskStation.local`, or nil until it's resolved. The
        /// service name often differs from it, so it can't be guessed.
        var host: String?

        var id: String { name }
    }

    enum State: Equatable, Sendable {
        case stopped
        case searching
        /// The user turned off Local Network access for Takeup, in Settings › Privacy & Security ›
        /// Local Network. Browsing carries on and finds servers if it's turned back on.
        case localNetworkDenied
        case failed(String)
    }

    private(set) var servers: [Server] = []
    private(set) var state: State = .stopped

    private var browser: NWBrowser?
    private var resolving: [String: Task<Void, Never>] = [:]

    static let serviceType = "_smb._tcp"

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: "local."), using: NWParameters())
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.update(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        self.browser = browser
        state = .searching
        browser.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        resolving.values.forEach { $0.cancel() }
        resolving = [:]
        servers = []
        state = .stopped
    }

    private func update(_ browserState: NWBrowser.State) {
        switch browserState {
        case .setup, .ready:
            state = .searching
        case .waiting(let error):
            // TN3179: a browse without Local Network access waits with kDNSServiceErr_PolicyDenied.
            state = Self.isPolicyDenied(error) ? .localNetworkDenied : .searching
            if state == .localNetworkDenied { ActivityLog.note("nas", "Can't look for NASes: Local Network access is off") }
        case .failed(let error):
            ActivityLog.problem("nas", "Looking for NASes failed: \(localized: error)")
            browser?.cancel()
            browser = nil
            state = Self.isPolicyDenied(error) ? .localNetworkDenied : .failed(error.localizedDescription)
        case .cancelled:
            break
        @unknown default:
            break
        }
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var found: [String: NWEndpoint] = [:]
        for result in results {
            if case .service(let name, _, _, _) = result.endpoint { found[name] = result.endpoint }
        }
        for (name, task) in resolving where found[name] == nil {
            task.cancel()
            resolving[name] = nil
        }
        let known = Dictionary(servers.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        servers = found.keys
            .map { known[$0] ?? Server(name: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for server in servers where server.host == nil && resolving[server.name] == nil {
            guard case .service(let name, let type, let domain, let interface) = found[server.name] else { continue }
            resolving[name] = Task { [weak self] in
                let host = await Self.firstAnswer {
                    try? await BonjourResolver.host(name: name, type: type, domain: domain, interfaceIndex: UInt32(interface?.index ?? 0))
                }
                guard let self, !Task.isCancelled else { return }
                resolving[name] = nil
                if let host, let index = servers.firstIndex(where: { $0.name == name }) {
                    servers[index].host = host
                } else if host == nil {
                    ActivityLog.note("nas", "Couldn't find the address of a server nearby")
                }
            }
        }
    }

    /// Asks again when there's no answer, as nothing else would until the servers found change,
    /// and a NAS that's waking up can miss the first time.
    nonisolated static func firstAnswer(tries: Int = 4, pause: Duration = .seconds(2), from ask: () async -> String?) async -> String? {
        for attempt in 0..<tries {
            if attempt > 0 { try? await Task.sleep(for: pause * attempt) }
            guard !Task.isCancelled else { return nil }
            if let answer = await ask() { return answer }
        }
        return nil
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return Int(code) == kDNSServiceErr_PolicyDenied }
        return false
    }
}

/// Resolves a Bonjour service to its DNS host name. Network framework browses but can't resolve,
/// and Apple points to DNS-SD for that
/// (https://developer.apple.com/forums/thread/673771).
nonisolated enum BonjourResolver {
    struct Failed: Error {
        let code: DNSServiceErrorType
    }

    struct TimedOut: Error {}

    private static let queue = DispatchQueue(label: "com.keeganjones.Takeup.bonjour-resolver")

    /// The host name without its trailing dot, e.g. `DiskStation.local`.
    static func host(name: String, type: String, domain: String, interfaceIndex: UInt32, timeout: Duration = .seconds(5)) async throws -> String {
        let operation = Operation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    operation.start(name: name, type: type, domain: domain, interfaceIndex: interfaceIndex, continuation: continuation)
                }
                queue.asyncAfter(deadline: .now() + timeout.seconds) { operation.finish(.failure(TimedOut())) }
            }
        } onCancel: {
            queue.async { operation.finish(.failure(CancellationError())) }
        }
    }

    /// One resolve. Only touched on `queue`, where DNS-SD also delivers its reply.
    private final class Operation: @unchecked Sendable {
        private var ref: DNSServiceRef?
        private var continuation: CheckedContinuation<String, any Error>?
        private var finished = false

        func start(name: String, type: String, domain: String, interfaceIndex: UInt32, continuation: CheckedContinuation<String, any Error>) {
            self.continuation = continuation
            if finished {
                finish(.failure(CancellationError()))
                return
            }
            // Kept alive by the timeout's closure until after `finish` deallocates the ref, so
            // the reply never sees a freed context.
            let context = Unmanaged.passUnretained(self).toOpaque()
            let reply: DNSServiceResolveReply = { _, _, _, error, _, host, _, _, _, context in
                guard let context else { return }
                let operation = Unmanaged<Operation>.fromOpaque(context).takeUnretainedValue()
                if error == kDNSServiceErr_NoError, let host {
                    var name = String(cString: host)
                    if name.hasSuffix(".") { name.removeLast() }
                    operation.finish(.success(name))
                } else {
                    operation.finish(.failure(Failed(code: error)))
                }
            }
            var ref: DNSServiceRef?
            let error = DNSServiceResolve(&ref, 0, interfaceIndex, name, type, domain, reply, context)
            guard error == kDNSServiceErr_NoError, let ref else {
                finish(.failure(Failed(code: error)))
                return
            }
            self.ref = ref
            let scheduled = DNSServiceSetDispatchQueue(ref, BonjourResolver.queue)
            if scheduled != kDNSServiceErr_NoError { finish(.failure(Failed(code: scheduled))) }
        }

        func finish(_ result: Result<String, any Error>) {
            finished = true
            if let ref {
                DNSServiceRefDeallocate(ref)
                self.ref = nil
            }
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
