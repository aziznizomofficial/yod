#if os(macOS)
import Foundation
import Testing
@testable import YodCore

// Sync against Anki's own sync server, started on this machine for each test and thrown away afterwards.
// Sandboxes play the owner's devices. Nothing here leaves 127.0.0.1.
//
// Runs only when told where to find a Python that has the `anki` package: YOD_PYTHON=/path/to/python swift test

struct SyncTestProblem: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// What the engine said was wrong with a call, or nil when the call went through.
func problem<T>(_ result: Result<T, any Error>) -> EngineError.Kind? {
    switch result {
    case .success: nil
    case .failure(let error): (error as? EngineError)?.kind ?? .UNRECOGNIZED(-1)
    }
}

func problem<T>(_ work: () throws -> T) -> EngineError.Kind? { problem(Result { try work() }) }

// MARK: - Plain sockets on this machine

private enum Socket {
    static func address(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    /// A broken connection must end a write with an error, not end the whole test run with a signal.
    static func quiet(_ socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Listen on a port the system picks, reachable from this machine only.
    static func listen() throws -> (socket: Int32, port: Int) {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = address(0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && Darwin.listen(socket, 16) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        guard socket >= 0, ready else {
            close(socket)
            throw SyncTestProblem("No free port on this machine.")
        }
        return (socket, Int(in_port_t(bigEndian: address.sin_port)))
    }

    static func connect(_ port: Int) -> Int32? {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        quiet(socket)
        var address = address(port)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if connected { return socket }
        close(socket)
        return nil
    }

    static func send(_ bytes: UnsafeRawBufferPointer, to socket: Int32) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let count = write(socket, bytes.baseAddress! + sent, bytes.count - sent)
            if count <= 0 { return false }
            sent += count
        }
        return true
    }
}

// MARK: - The server

/// Anki's own sync server from its Python package, with one account (test / test) kept in a temporary folder.
final class SyncServer {
    static var python: String? { ProcessInfo.processInfo.environment["YOD_PYTHON"] }
    static var isInstalled: Bool { python.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false }

    let port: Int
    private let folder: URL
    private let process = Process()
    private let ended = DispatchSemaphore(value: 0)

    var endpoint: String { "http://127.0.0.1:\(port)/" }
    /// What the server wrote down, with a line for every request it has answered.
    var log: String { (try? String(contentsOf: folder.appending(path: "server.log"), encoding: .utf8)) ?? "" }

    init() throws {
        guard let python = Self.python else { throw SyncTestProblem("YOD_PYTHON is not set.") }
        folder = FileManager.default.temporaryDirectory.appending(path: "yod-sync-\(UUID().uuidString)")
        let data = folder.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let probe = try Socket.listen()
        close(probe.socket)
        port = probe.port

        let logFile = folder.appending(path: "server.log")
        FileManager.default.createFile(atPath: logFile.path(percentEncoded: false), contents: nil)
        let output = try FileHandle(forWritingTo: logFile)
        // The shell stands guard: it stops the server once this test process is gone, even after a crash.
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", """
            "$0" -m anki.syncserver &
            server=$!
            trap 'kill $server 2>/dev/null; exit 0' TERM INT
            while kill -0 $PPID 2>/dev/null && kill -0 $server 2>/dev/null; do sleep 0.1; done
            kill $server 2>/dev/null
            """, python]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "SYNC_USER1": "test:test", "SYNC_BASE": data.path(percentEncoded: false),
            "SYNC_HOST": "127.0.0.1", "SYNC_PORT": "\(port)",
        ]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        // Waiting with waitUntilExit hangs when the wait happens on another thread than the start.
        process.terminationHandler = { [ended] _ in ended.signal() }
        try process.run()
        try? output.close()

        // Ready when this very server says so in its log ("listening addr=127.0.0.1:<port>") and answers. A port
        // that merely answers could belong to another test run that was given the same number a moment later.
        let deadline = Date.now.addingTimeInterval(30)
        while true {
            if log.contains("listening"), let probe = Socket.connect(port) {
                close(probe)
                break
            }
            guard process.isRunning, Date.now < deadline else {
                let said = log
                stop()
                throw SyncTestProblem("The sync server did not start. \(said)")
            }
            usleep(20_000)
        }
    }

    deinit { stop() }

    func stop() {
        if process.isRunning {
            process.terminate()
            _ = ended.wait(timeout: .now() + 5)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// How many requests for `path` the server has answered so far.
    func requests(_ path: String) -> Int {
        log.split(separator: "\n").count { $0.contains("\"\(path)\"") && $0.contains("finished") }
    }

    /// Wait until the server has dealt with more than `count` requests for `path`.
    func waitForRequest(_ path: String, moreThan count: Int = 0, seconds: Double = 10) throws {
        let deadline = Date.now.addingTimeInterval(seconds)
        while requests(path) <= count {
            guard Date.now < deadline else { throw SyncTestProblem("The server never saw \(path).") }
            usleep(5_000)
        }
    }
}

// MARK: - A line that can hang or drop

/// Carries bytes between a device and the server. It can hold them back part-way, like a connection that hangs,
/// or drop every connection, like a phone that leaves Wi-Fi.
final class Relay: @unchecked Sendable {
    enum Direction { case up, down }

    let port: Int
    private let target: Int
    private let listener: Int32
    private let state = NSCondition()
    private var allowance: [Direction: Int] = [:]
    private var holding = false
    private var stopped = false
    private var sockets: Set<Int32> = []

    var endpoint: String { "http://127.0.0.1:\(port)/" }

    init(to target: Int) throws {
        let listening = try Socket.listen()
        listener = listening.socket
        port = listening.port
        self.target = target
        Thread.detachNewThread { [self] in
            while true {
                let device = accept(listener, nil, nil)
                if state.withLock({ stopped }) || device < 0 {
                    close(device)
                    break
                }
                Thread.detachNewThread { [self] in serve(device) }
            }
            close(listener)
        }
    }

    /// Let this many more bytes through towards the server (`up`) or towards the device (`down`), then hold the rest.
    func hold(_ direction: Direction, after bytes: Int) {
        state.withLock {
            allowance[direction] = bytes
            holding = false
        }
    }

    /// True once bytes are waiting at the hold point.
    var isHolding: Bool { state.withLock { holding } }

    func waitUntilHolding(seconds: Double = 20) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !isHolding {
            guard ContinuousClock.now < deadline else { throw SyncTestProblem("Nothing reached the hold point.") }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Let everything through again.
    func release() {
        state.withLock {
            allowance = [:]
            holding = false
            state.broadcast()
        }
    }

    /// Drop every open connection. New ones work normally.
    func cut() {
        state.withLock {
            sockets.forEach { shutdown($0, SHUT_RDWR) }
            allowance = [:]
            holding = false
            state.broadcast()
        }
    }

    func stop() {
        let wasStopped = state.withLock {
            let was = stopped
            stopped = true
            sockets.forEach { shutdown($0, SHUT_RDWR) }
            state.broadcast()
            return was
        }
        // Wake the thread that waits for callers, so that it sees the end.
        if !wasStopped, let wake = Socket.connect(port) { close(wake) }
    }

    private func serve(_ device: Int32) {
        Socket.quiet(device)
        guard let server = Socket.connect(target) else {
            close(device)
            return
        }
        state.withLock { sockets.formUnion([device, server]) }
        let both = DispatchGroup()
        for (from, to, direction) in [(device, server, Direction.up), (server, device, Direction.down)] {
            both.enter()
            Thread.detachNewThread { [self] in
                pump(from, to, direction)
                both.leave()
            }
        }
        both.wait()
        state.withLock { sockets.subtract([device, server]) }
        close(device)
        close(server)
    }

    private func pump(_ from: Int32, _ to: Int32, _ direction: Direction) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(from, &buffer, buffer.count)
            guard count > 0 else { break }
            guard pass(count, direction), buffer.withUnsafeBytes({ Socket.send(.init(rebasing: $0[..<count]), to: to) }) else {
                // Stopped, cut, or the other end went away: take the whole connection down.
                shutdown(from, SHUT_RDWR)
                shutdown(to, SHUT_RDWR)
                return
            }
        }
        shutdown(to, SHUT_WR)
    }

    /// Wait until `count` more bytes may go through. False when the relay was stopped meanwhile.
    private func pass(_ count: Int, _ direction: Direction) -> Bool {
        state.lock()
        defer { state.unlock() }
        while !stopped, let left = allowance[direction] {
            if left >= count {
                allowance[direction] = left - count
                break
            }
            holding = true
            state.wait()
        }
        return !stopped
    }
}

/// Answers every request with "moved for good" and another address, as AnkiWeb does when an account lives on
/// another of its machines.
final class Signpost: @unchecked Sendable {
    let port: Int
    private let listener: Int32
    private let state = NSLock()
    private var stopped = false
    private var answered = 0

    var endpoint: String { "http://127.0.0.1:\(port)/" }
    var requests: Int { state.withLock { answered } }

    init(to address: String) throws {
        let listening = try Socket.listen()
        listener = listening.socket
        port = listening.port
        Thread.detachNewThread { [self] in
            while true {
                let caller = accept(listener, nil, nil)
                if state.withLock({ stopped }) || caller < 0 {
                    close(caller)
                    break
                }
                Socket.quiet(caller)
                var patience = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(caller, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
                // Hear the request out first: its header, then its body up to the closing chunk.
                var heard: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 4096)
                while !heard.suffix(5).elementsEqual(Array("0\r\n\r\n".utf8)) {
                    let count = read(caller, &buffer, buffer.count)
                    guard count > 0 else { break }
                    heard += buffer[..<count]
                }
                let reply = "HTTP/1.1 308 Permanent Redirect\r\nLocation: \(address)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = Array(reply.utf8).withUnsafeBytes { Socket.send($0, to: caller) }
                state.withLock { answered += 1 }
                close(caller)
            }
            close(listener)
        }
    }

    func stop() {
        let wasStopped = state.withLock {
            let was = stopped
            stopped = true
            return was
        }
        if !wasStopped, let wake = Socket.connect(port) { close(wake) }
    }
}

// MARK: - A device

/// One of the owner's devices: its own collection and its sign-in.
final class Device {
    let box: Sandbox
    var auth = Anki_Sync_SyncAuth()
    var engine: Engine { box.engine }

    init(_ endpoint: String, box: Sandbox? = nil) throws {
        self.box = try box ?? Sandbox()
        auth = try Self.signIn(self.box.engine, endpoint)
    }

    static func signIn(_ engine: Engine, _ endpoint: String, name: String = "test", password: String = "test") throws -> Anki_Sync_SyncAuth {
        var request = Anki_Sync_SyncLoginRequest()
        request.username = name
        request.password = password
        request.endpoint = endpoint
        return try engine.syncLogin(request)
    }

    func syncRequest(media: Bool = false) -> Anki_Sync_SyncCollectionRequest {
        var request = Anki_Sync_SyncCollectionRequest()
        request.auth = auth
        request.syncMedia = media
        return request
    }

    /// The first half of the Sync button: merge when that is possible, and say what else is needed.
    ///
    /// Anki tells whether there is anything to sync by comparing each side's time of last change, to the
    /// millisecond, and a sync ends by giving both sides the same time. A change made in that very millisecond
    /// would go unnoticed until the next change. No person is that fast, but a test is, so each sync is followed
    /// by a short pause.
    @discardableResult
    func sync(media: Bool = false) throws -> Anki_Sync_SyncCollectionResponse {
        defer { usleep(3_000) }
        return try engine.syncCollection(syncRequest(media: media))
    }

    func replaceRequest(upload: Bool, thenMediaFrom usn: Int32? = nil) -> Anki_Sync_FullUploadOrDownloadRequest {
        var request = Anki_Sync_FullUploadOrDownloadRequest()
        request.auth = auth
        request.upload = upload
        if let usn { request.serverUsn = usn }
        return request
    }

    /// The second half: put one whole side in place of the other.
    func replace(upload: Bool, thenMediaFrom usn: Int32? = nil) throws {
        defer { usleep(3_000) }
        try engine.fullUploadOrDownload(replaceRequest(upload: upload, thenMediaFrom: usn))
    }

    /// Media carries on in the background after a sync. Wait for it to end; if it failed, the reason is thrown here.
    func waitForMedia(seconds: Double = 30) throws {
        let deadline = Date.now.addingTimeInterval(seconds)
        while try engine.mediaSyncStatus(startingAgainWith: auth).active {
            guard Date.now < deadline else { throw SyncTestProblem("The media sync did not end.") }
            usleep(10_000)
        }
    }

    func syncWithMedia() throws {
        #expect(try sync(media: true).required == .noChanges)
        try waitForMedia()
    }

    func media(_ name: String) -> Data? { try? Data(contentsOf: box.files.media.appending(path: name)) }

    func notes(_ search: String = "") throws -> Int { try engine.searchNotes(search).count }

    /// Study the deck the sandbox adds to, and hand back the card on top.
    func topCard() throws -> Anki_Scheduler_QueuedCards.QueuedCard {
        try engine.setCurrentDeck(.init(engine.deck(named: "Test")))
        return try #require(box.queue().cards.first)
    }

    /// The part of a card that scheduling decides.
    func schedule(_ card: Int64) throws -> [Int64] {
        let card = try engine.getCard(.init(card))
        return [Int64(card.queue), Int64(card.ctype), Int64(card.due), Int64(card.interval), Int64(card.reps),
                Int64(card.lapses), Int64(card.remainingSteps), Int64(card.easeFactor)]
    }

    func reviews(_ card: Int64) throws -> Int { try engine.cardStats(.init(card)).revlog.count }

    /// Notes that cannot be squeezed small, so that moving them takes many requests and many bytes.
    func addHeavyNotes(_ count: Int, bytes: Int = 3000) throws {
        let type = try engine.getNotetypeIdByName(.init("Basic"))
        let deck = try engine.deck(named: "Test")
        var batch = Anki_Notes_AddNotesRequest()
        for index in 0..<count {
            var noise = [UInt8](repeating: 0, count: bytes)
            arc4random_buf(&noise, bytes)
            var request = Anki_Notes_AddNoteRequest()
            request.note = try engine.newNote(type)
            request.note.fields = ["heavy \(index)", Data(noise).base64EncodedString()]
            request.deckID = deck
            batch.requests.append(request)
        }
        _ = try engine.addNotes(batch)
    }

    func addMedia(_ name: String, bytes: Int = 2000) throws -> Data {
        var noise = [UInt8](repeating: 0, count: bytes)
        arc4random_buf(&noise, bytes)
        let data = Data(noise)
        #expect(try engine.addMedia(data, name: name) == name)
        return data
    }
}

/// Two devices holding the same collection: the first uploaded it, the second downloaded it.
func pair(_ endpoint: String, cards: Int = 2, media: Bool = false) throws -> (Device, Device) {
    let first = try Device(endpoint)
    for index in 1...cards { try first.box.add("Basic", ["Q\(index)", "A\(index)"]) }
    let up = try first.sync()
    #expect(up.required == .fullUpload)
    try first.replace(upload: true, thenMediaFrom: media ? up.serverMediaUsn : nil)
    try first.waitForMedia()
    let second = try Device(endpoint)
    let down = try second.sync()
    #expect(down.required == .fullDownload)
    try second.replace(upload: false, thenMediaFrom: media ? down.serverMediaUsn : nil)
    try second.waitForMedia()
    return (first, second)
}

// MARK: - The tests

@Suite(.serialized, .enabled(if: SyncServer.isInstalled, "YOD_PYTHON does not point to a Python with the anki package."))
struct SyncTests {
    // MARK: Signing in

    @Test func aWrongPasswordOrAnOldKeyIsASignInProblem() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let box = try Sandbox()
        #expect(problem { try Device.signIn(box.engine, server.endpoint, password: "wrong") } == .syncAuthError)
        #expect(problem { try Device.signIn(box.engine, server.endpoint, name: "nobody") } == .syncAuthError)

        let phone = try Device(server.endpoint, box: box)
        #expect(!phone.auth.hkey.isEmpty)
        try box.add("Basic", ["kept", "1"])
        // The key stops working, as after a password change on AnkiWeb.
        phone.auth.hkey = "0000000000000000"
        let error = #expect(throws: EngineError.self) { try phone.sync() }
        #expect(error?.isSignInProblem == true)
        #expect(try phone.notes("kept") == 1)
    }

    @Test func aServerThatIsGoneReadsAsOffline() throws {
        let server = try SyncServer()
        let phone = try Device(server.endpoint)
        try phone.box.add("Basic", ["kept", "1"])
        server.stop()
        let error = #expect(throws: EngineError.self) { try phone.sync() }
        #expect(error?.isOffline == true)
        #expect(try phone.notes("kept") == 1)
    }

    @Test func anAccountThatMovedReportsItsNewAddress() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let signpost = try Signpost(to: server.endpoint)
        defer { signpost.stop() }
        let phone = try Device(server.endpoint)
        try phone.box.add("Basic", ["Q", "A"])

        // The phone still knows the old address. The check follows the sign once and reports where it led.
        phone.auth.endpoint = signpost.endpoint
        let response = try phone.sync()
        #expect(response.required == .fullUpload)
        #expect(response.hasNewEndpoint && response.newEndpoint == server.endpoint)
        #expect(signpost.requests == 1)
        // The upload does not follow signs, so the new address has to be stored and used from here on.
        #expect(problem { try phone.replace(upload: true) } != nil)
        #expect(try phone.notes() == 1, "a refused upload leaves the collection open and whole")
        phone.auth.endpoint = response.newEndpoint
        try phone.replace(upload: true)
        #expect(try phone.sync().required == .noChanges)
    }

    // MARK: Whole collections

    @Test func theFirstSyncUploadsAndASecondDeviceDownloads() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let mac = try Device(server.endpoint)
        try mac.box.add("Basic", ["kitob", "book"], tags: ["noun"])
        try mac.box.add("Basic", ["qalam", "pen"])
        let studied = try mac.topCard()
        try mac.box.answer(studied, .good)

        // The server has no cards yet, so the only way is up.
        #expect(try mac.sync().required == .fullUpload)
        try mac.replace(upload: true)
        #expect(try mac.sync().required == .noChanges)
        #expect(try mac.notes() == 2, "the collection is open again after the upload")

        // A new device has no cards, so the only way is down.
        let phone = try Device(server.endpoint)
        #expect(try phone.sync().required == .fullDownload)
        try phone.replace(upload: false)
        #expect(try phone.sync().required == .noChanges)
        #expect(try phone.notes("deck:Test") == 2 && phone.notes("tag:noun kitob") == 1)
        // The review came along: the same schedule, and its line in the history.
        #expect(try phone.schedule(studied.card.id) == mac.schedule(studied.card.id))
        #expect(try phone.reviews(studied.card.id) == 1)
        // Studying carries straight on from the downloaded copy.
        let next = try phone.topCard()
        #expect(next.card.id != studied.card.id)
        try phone.box.answer(next, .good)
        #expect(try phone.sync().required == .noChanges)
        #expect(try mac.sync().required == .noChanges)
        #expect(try mac.schedule(next.card.id) == phone.schedule(next.card.id))
    }

    @Test func aDeviceWithoutCardsIsOnlyOfferedTheDownloadAndLosesWhatItMade() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let mac = try Device(server.endpoint)
        try mac.box.add("Basic", ["Q", "A"])
        #expect(try mac.sync().required == .fullUpload)
        try mac.replace(upload: true)

        // No cards yet on the phone, but an afternoon of preparation: a deck tree and a note type of its own.
        let phone = try Device(server.endpoint)
        _ = try phone.engine.deck(named: "Mine::Chapter 1")
        var type = try phone.box.notetype("Basic")
        type.id = 0
        type.name = "Mine"
        _ = try phone.engine.addNotetype(type)

        // The engine does not call this a conflict. Whoever goes on without asking throws the preparation away.
        #expect(try phone.sync().required == .fullDownload)
        try phone.replace(upload: false)
        #expect(try !phone.engine.deckNames().contains { $0.name.hasPrefix("Mine") })
        #expect(try !phone.engine.getNotetypeNames().entries.contains { $0.name == "Mine" })
    }

    // MARK: Merging

    @Test func changesMergeBothWays() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint, cards: 3)

        // From the Mac: a new note, an edit and a review.
        try mac.box.add("Basic", ["from the Mac", "1"])
        var edited = try mac.engine.getNote(.init(mac.engine.searchNotes("Q1")[0]))
        edited.fields[1] = "edited on the Mac"
        var update = Anki_Notes_UpdateNotesRequest()
        update.notes = [edited]
        _ = try mac.engine.updateNotes(update)
        let first = try mac.topCard()
        try mac.box.answer(first, .good)
        #expect(try mac.sync().required == .noChanges, "after a merge nothing is left to do")
        #expect(try phone.sync().required == .noChanges)
        #expect(try phone.notes("\"from the Mac\"") == 1 && phone.notes("\"edited on the Mac\"") == 1)
        #expect(try phone.schedule(first.card.id) == mac.schedule(first.card.id))
        #expect(try phone.reviews(first.card.id) == 1)

        // From the phone: a deletion and a review of another card.
        try phone.engine.remove(notes: phone.engine.searchNotes("Q3"))
        let second = try phone.topCard()
        #expect(second.card.id != first.card.id)
        try phone.box.answer(second, .easy)
        #expect(!(try phone.engine.getUndoStatus().undo.isEmpty))
        try phone.sync()
        #expect(try phone.engine.getUndoStatus().undo.isEmpty, "what has been synced can no longer be undone")
        try mac.sync()
        #expect(try mac.notes("Q3") == 0)
        #expect(try mac.schedule(second.card.id) == phone.schedule(second.card.id))

        // Both at once: each side holds something the other lacks. A note is known by the millisecond it was made
        // in, so two devices adding in the very same millisecond would count as one note. That is Anki's own rule.
        try mac.box.add("Basic", ["only on the Mac", "1"])
        Thread.sleep(forTimeInterval: 0.01)
        try phone.box.add("Basic", ["only on the phone", "1"])
        try mac.sync()
        try phone.sync()
        try mac.sync()
        for device in [mac, phone] {
            let all = try device.notes(), fromMac = try device.notes("\"only on the Mac\"")
            let fromPhone = try device.notes("\"only on the phone\"")
            #expect(all == 5)
            #expect(fromMac == 1)
            #expect(fromPhone == 1)
            let problems = try device.engine.checkDatabase().problems
            #expect(problems.isEmpty)
        }
    }

    @Test func theSameCardAnsweredOnBothDevicesKeepsBothReviews() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint, cards: 1)
        let onMac = try mac.topCard(), onPhone = try phone.topCard()
        #expect(onMac.card.id == onPhone.card.id)
        try mac.box.answer(onMac, .easy)
        // Cards carry their time of change in whole seconds, and the later one wins.
        Thread.sleep(forTimeInterval: 1.1)
        try phone.box.answer(onPhone, .again)
        let later = try phone.schedule(onPhone.card.id)

        try mac.sync()
        try phone.sync()
        try mac.sync()
        #expect(try mac.schedule(onMac.card.id) == later && phone.schedule(onMac.card.id) == later)
        #expect(try mac.reviews(onMac.card.id) == 2 && phone.reviews(onMac.card.id) == 2)
    }

    @Test func anAnswerPreparedBeforeASyncChangedTheCardIsRefused() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint, cards: 2)
        // The phone shows a card. Meanwhile the same card is answered on the Mac, and a sync brings that in.
        let shown = try phone.topCard()
        let onMac = try mac.topCard()
        #expect(onMac.card.id == shown.card.id)
        try mac.box.answer(onMac, .easy)
        try mac.sync()
        try phone.sync()

        #expect(problem { try phone.box.answer(shown, .again) } == .invalidInput)
        #expect(try phone.schedule(shown.card.id) == mac.schedule(shown.card.id))
        #expect(try phone.reviews(shown.card.id) == 1)
        // The queue has moved on to a card that can be answered.
        let next = try #require(phone.box.queue().cards.first)
        #expect(next.card.id != shown.card.id)
        try phone.box.answer(next, .good)
    }

    /// A merge empties the undo history (rslib/src/sync/collection/normal.rs, `discard_undo_and_study_queues`).
    /// A sync that runs while a study session is open therefore takes away Undo for the answers just given.
    @Test func aMergeTakesAwayUndoForTheAnswersJustGiven() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (_, phone) = try pair(server.endpoint, cards: 2)
        let shown = try phone.topCard()
        try phone.box.answer(shown, .again)
        #expect(try phone.engine.getUndoStatus().undo.isEmpty == false)

        try phone.sync()
        #expect(try phone.engine.getUndoStatus().undo.isEmpty, "nothing is left to undo")
        #expect(try phone.reviews(shown.card.id) == 1, "the answer itself is kept")
    }

    // MARK: A choice between two copies

    @Test func aChangeToANoteTypeNeedsAChoiceAndNothingMovesBeforeIt() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint)

        var type = try mac.box.notetype("Basic")
        var field = Anki_Notetypes_Notetype.Field()
        field.name = "Example"
        field.config.fontName = "Arial"
        field.config.fontSize = 20
        type.fields.append(field)
        _ = try mac.engine.updateNotetype(type)
        try mac.box.add("Basic", ["made on the Mac", "1", "with an example"])
        try phone.box.add("Basic", ["made on the phone", "1"])

        // Asking changes nothing on either side: the server still has what the phone last saw.
        #expect(try mac.sync().required == .fullSync)
        #expect(try mac.sync().required == .fullSync)
        #expect(try mac.notes() == 3)
        // The Mac's copy is chosen.
        try mac.replace(upload: true)
        #expect(try mac.sync().required == .noChanges)

        // Now the phone differs from the server in a way that cannot be merged, and has work of its own.
        #expect(try phone.sync().required == .fullSync)
        #expect(try phone.notes("\"made on the phone\"") == 1, "nothing is replaced before the choice")
        // Taking the server's copy gives up the phone's own note. That is why it has to be a choice.
        try phone.replace(upload: false)
        #expect(try phone.notes("\"made on the phone\"") == 0 && phone.notes("\"made on the Mac\"") == 1)
        #expect(try phone.box.notetype("Basic").fields.map(\.name) == ["Front", "Back", "Example"])
        #expect(try phone.sync().required == .noChanges)
    }

    @Test func aRestoredBackupNeedsAChoiceInsteadOfMergingAway() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint)
        let backups = phone.box.files.folder.appending(path: "backups")
        #expect(try phone.engine.backup(to: backups, force: true))
        let backup = try #require(FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).first)

        try mac.box.add("Basic", ["added after the backup", "1"])
        try mac.sync()
        try phone.sync()
        #expect(try phone.notes() == 3)

        try phone.engine.close()
        try phone.engine.replaceCollection(phone.box.files, with: backup)
        try phone.engine.open(phone.box.files)
        #expect(try phone.notes() == 2)
        // An ordinary sync would bring the later note straight back. The engine asks which copy is meant instead.
        #expect(try phone.sync().required == .fullSync)
        #expect(try phone.notes() == 2)
    }

    // MARK: Media

    @Test func mediaTravelsBothWays() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let mac = try Device(server.endpoint)
        let picture = try mac.addMedia("picture.png")
        try mac.box.add("Basic", ["Q", "<img src=\"picture.png\">"])
        let up = try mac.sync(media: true)
        #expect(up.required == .fullUpload)
        #expect(try !mac.engine.mediaSyncStatus().active, "media waits until the collections agree")
        try mac.replace(upload: true, thenMediaFrom: up.serverMediaUsn)
        try mac.waitForMedia()

        let phone = try Device(server.endpoint)
        let down = try phone.sync(media: true)
        #expect(down.required == .fullDownload)
        try phone.replace(upload: false, thenMediaFrom: down.serverMediaUsn)
        try phone.waitForMedia()
        #expect(phone.media("picture.png") == picture)

        // Back the other way, with an ordinary sync.
        let sound = try phone.addMedia("sound.mp3")
        try phone.box.add("Basic", ["Q2", "[sound:sound.mp3]"])
        try phone.syncWithMedia()
        try mac.syncWithMedia()
        #expect(mac.media("sound.mp3") == sound)
        #expect(try mac.notes("sound.mp3") == 1)

        // A file thrown away on one device goes from the other too.
        var trash = Anki_Media_TrashMediaFilesRequest()
        trash.fnames = ["picture.png"]
        try mac.engine.trashMediaFiles(trash)
        try mac.syncWithMedia()
        try phone.syncWithMedia()
        #expect(phone.media("picture.png") == nil && phone.media("sound.mp3") == sound)
    }

    /// The list of pictures and sounds can break on its own. A transfer that finds it broken starts again.
    @Test func aBrokenListDoesNotCutATransferShort() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, phone) = try pair(server.endpoint, media: true)
        let picture = try mac.addMedia("late.png"), sound = try phone.addMedia("early.mp3")
        try mac.syncWithMedia()
        phone.box.files.forgetSyncedMedia()
        try Data(repeating: 0x55, count: 30_000).write(to: phone.box.files.mediaDB)
        #expect(phone.box.files.hasDamagedMediaList)
        try phone.syncWithMedia()
        #expect(phone.media("late.png") == picture && phone.media("early.mp3") == sound)
        try mac.syncWithMedia()
        #expect(mac.media("early.mp3") == sound)
    }

    @Test func aMediaProblemIsReportedOnlyOnce() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (_, phone) = try pair(server.endpoint)
        _ = try phone.addMedia("picture.png")
        var auth = phone.auth
        auth.hkey = "0000000000000000"
        try phone.engine.syncMedia(auth)
        // The status call is the only place where a failed media sync shows. Whoever drops that error hides it for good.
        let error = #expect(throws: EngineError.self) { try phone.waitForMedia() }
        #expect(error?.isSignInProblem == true)
        #expect(try !phone.engine.mediaSyncStatus().active)
        // The file still waits to be sent, and goes with the next good sync.
        try phone.engine.syncMedia(phone.auth)
        try phone.waitForMedia()
        #expect(server.requests("/msync/uploadChanges") == 1)
    }

    // MARK: A collection carried over by hand

    /// A device made from a raw copy of another one's files, as the first-run transfer does.
    private func carriedOver(from other: Device, to endpoint: String, leavingOut: [String] = []) throws -> Device {
        try other.engine.close()
        let copy = try Sandbox(copying: other.box.files.folder)
        try other.engine.open(other.box.files)
        try copy.engine.close()
        for name in leavingOut { try FileManager.default.removeItem(at: copy.files.folder.appending(path: name)) }
        try copy.engine.open(copy.files)
        return try Device(endpoint, box: copy)
    }

    @Test func aCollectionCarriedOverByHandSyncsOnWithoutAChoice() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, other) = try pair(server.endpoint, media: true)
        let picture = try mac.addMedia("picture.png")
        try mac.syncWithMedia()
        try other.syncWithMedia()

        let phone = try carriedOver(from: other, to: server.endpoint)
        #expect(try phone.sync(media: true).required == .noChanges)
        try phone.waitForMedia()
        let card = try phone.topCard()
        try phone.box.answer(card, .good)
        try phone.syncWithMedia()
        try mac.syncWithMedia()
        #expect(try mac.schedule(card.card.id) == phone.schedule(card.card.id))
        #expect(mac.media("picture.png") == picture && phone.media("picture.png") == picture)
    }

    @Test func aCarriedOverMediaListWithoutItsFilesDeletesThemEverywhere() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, other) = try pair(server.endpoint, media: true)
        _ = try mac.addMedia("picture.png")
        try mac.syncWithMedia()
        try other.syncWithMedia()

        // collection.media.db2 arrives, the picture itself does not: a copy that was cut short.
        let phone = try carriedOver(from: other, to: server.endpoint, leavingOut: ["collection.media/picture.png"])
        try phone.syncWithMedia()
        try mac.syncWithMedia()
        #expect(mac.media("picture.png") == nil, "the engine takes the missing file for a deletion and passes it on")
    }

    @Test func withoutTheCarriedOverMediaListMissingFilesComeBackInstead() throws {
        let server = try SyncServer()
        defer { server.stop() }
        let (mac, other) = try pair(server.endpoint, media: true)
        let picture = try mac.addMedia("picture.png")
        let sound = try mac.addMedia("sound.mp3")
        try mac.syncWithMedia()
        try other.syncWithMedia()

        let phone = try carriedOver(from: other, to: server.endpoint,
                                    leavingOut: ["collection.media.db2", "collection.media/picture.png"])
        let uploads = server.requests("/msync/uploadChanges")
        try phone.syncWithMedia()
        try mac.syncWithMedia()
        #expect(mac.media("picture.png") == picture && phone.media("picture.png") == picture)
        #expect(mac.media("sound.mp3") == sound && phone.media("sound.mp3") == sound)
        #expect(server.requests("/msync/uploadChanges") == uploads, "nothing is sent again, and nothing is deleted")
    }

    // MARK: Stopping half-way

    @Test func stoppingAMergeHalfWayLosesNothing() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let (mac, phone) = try pair(server.endpoint)
        phone.auth.endpoint = relay.endpoint
        // Something for the phone to receive, made before the phone's own notes so that no two share a millisecond.
        try mac.box.add("Basic", ["made on the Mac meanwhile", "1"])
        try mac.sync()
        try await Task.sleep(for: .milliseconds(10))
        // Enough for eight requests of about 80 kB each, so the hold falls after the first and before the last.
        try phone.addHeavyNotes(1000, bytes: 600)

        let chunks = server.requests("/sync/applyChunk")
        relay.hold(.up, after: 250_000)
        let engine = phone.engine, request = phone.syncRequest()
        let running = Task { try await engine.perform { try $0.syncCollection(request) } }
        try await relay.waitUntilHolding()
        #expect(server.requests("/sync/applyChunk") > chunks, "the server has taken in the first part")
        try await engine.performNow { try $0.abortSync() }
        let outcome = await running.result
        #expect(problem(outcome) == .interrupted)
        relay.release()

        // The phone is as it was before the sync, and the server has dropped the part it had received.
        let kept = try phone.notes(), early = try phone.notes("\"made on the Mac meanwhile\"")
        #expect(kept == 1002 && early == 0)
        try server.waitForRequest("/sync/abort")
        #expect(try mac.sync().required == .noChanges)
        let leaked = try mac.engine.searchCards("").count
        #expect(leaked == 3)

        // The next sync finishes the job in both directions.
        #expect(try phone.sync().required == .noChanges)
        #expect(try mac.sync().required == .noChanges)
        for device in [mac, phone] {
            let notes = try device.notes(), cards = try device.engine.searchCards("").count
            #expect(notes == 1003)
            #expect(cards == 1003)
            let problems = try device.engine.checkDatabase().problems
            #expect(problems.isEmpty)
        }
    }

    @Test func stoppingADownloadHalfWayKeepsTheCollectionThatWasThere() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let mac = try Device(server.endpoint)
        try mac.addHeavyNotes(300)
        #expect(try mac.sync().required == .fullUpload)
        try mac.replace(upload: true)

        let phone = try Device(relay.endpoint)
        try phone.box.add("Basic", ["made on the phone", "1"])
        #expect(try phone.sync().required == .fullSync)

        relay.hold(.down, after: 100_000)
        let engine = phone.engine, request = phone.replaceRequest(upload: false)
        let running = Task { try await engine.perform { try $0.fullUploadOrDownload(request) } }
        try await relay.waitUntilHolding()
        try await engine.performNow { try $0.abortSync() }
        let outcome = await running.result
        #expect(problem(outcome) == .interrupted)
        relay.release()

        #expect(try phone.notes() == 1 && phone.notes("\"made on the phone\"") == 1, "open again, with its own note")
        let files = try FileManager.default.contentsOfDirectory(atPath: phone.box.files.folder.path(percentEncoded: false))
        #expect(files.filter { !$0.hasPrefix("collection.") }.isEmpty, "no half-downloaded file is left behind: \(files)")
        // The choice is still open, and this time it goes through.
        #expect(try phone.sync().required == .fullSync)
        try phone.replace(upload: false)
        #expect(try phone.notes() == 300)
    }

    @Test func aLineThatDropsDuringADownloadKeepsTheCollectionThatWasThere() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let mac = try Device(server.endpoint)
        try mac.addHeavyNotes(300)
        #expect(try mac.sync().required == .fullUpload)
        try mac.replace(upload: true)

        let phone = try Device(relay.endpoint)
        try phone.box.add("Basic", ["made on the phone", "1"])
        #expect(try phone.sync().required == .fullSync)

        relay.hold(.down, after: 100_000)
        let engine = phone.engine, request = phone.replaceRequest(upload: false)
        let running = Task { try await engine.perform { try $0.fullUploadOrDownload(request) } }
        try await relay.waitUntilHolding()
        relay.cut()
        let outcome = await running.result
        // Not `networkError`: a line lost in the middle of a transfer does not read as being offline.
        #expect(problem(outcome) == .syncOtherError)

        #expect(try phone.notes() == 1 && phone.notes("\"made on the phone\"") == 1)
        #expect(try phone.sync().required == .fullSync)
        try phone.replace(upload: false)
        #expect(try phone.notes() == 300)
    }

    @Test func stoppingAnUploadHalfWayKeepsTheServersCopy() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let (mac, _) = try pair(server.endpoint)

        let phone = try Device(relay.endpoint)
        try phone.addHeavyNotes(300)
        #expect(try phone.sync().required == .fullSync)

        relay.hold(.up, after: 100_000)
        let engine = phone.engine, request = phone.replaceRequest(upload: true)
        let running = Task { try await engine.perform { try $0.fullUploadOrDownload(request) } }
        try await relay.waitUntilHolding()
        try await engine.performNow { try $0.abortSync() }
        let outcome = await running.result
        #expect(problem(outcome) == .interrupted)
        // What had not passed yet never arrives. (Let through, the rest of a small upload would still complete it:
        // the next test.)
        relay.cut()

        #expect(try phone.notes() == 300, "open again and whole")
        #expect(try mac.sync().required == .noChanges, "the server still has the copy the Mac knows")
        #expect(try phone.sync().required == .fullSync)
        try phone.replace(upload: true)
        #expect(try mac.sync().required == .fullSync)
    }

    /// Stop cannot call back what has already left. Once the whole upload has reached the server, the server keeps
    /// it, although the phone is told the upload was interrupted. The next sync finds the two sides equal, so
    /// nothing is lost and nothing is asked, but a screen must not promise that Stop kept the other copy.
    @Test func anUploadStoppedAfterItLeftThePhoneHasStillHappened() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let (mac, _) = try pair(server.endpoint)

        let phone = try Device(relay.endpoint)
        try phone.addHeavyNotes(300)
        #expect(try phone.sync().required == .fullSync)

        let uploads = server.requests("/sync/upload")
        relay.hold(.down, after: 0) // the server's answer does not come back
        let engine = phone.engine, request = phone.replaceRequest(upload: true)
        let running = Task { try await engine.perform { try $0.fullUploadOrDownload(request) } }
        try server.waitForRequest("/sync/upload", moreThan: uploads)
        try await engine.performNow { try $0.abortSync() }
        let outcome = await running.result
        #expect(problem(outcome) == .interrupted)
        relay.release()

        #expect(try phone.notes() == 300)
        #expect(try phone.sync().required == .noChanges, "the server has the phone's copy")
        #expect(try mac.sync().required == .fullSync, "and the Mac now differs from it")
    }

    @Test func stoppingMediaHalfWayLeavesTheRestForNextTime() async throws {
        let server = try SyncServer()
        defer { server.stop() }
        let relay = try Relay(to: server.port)
        defer { relay.stop() }
        let (mac, phone) = try pair(server.endpoint, media: true)
        var sent: [String: Data] = [:]
        for name in ["one.png", "two.png", "three.png"] { sent[name] = try mac.addMedia(name, bytes: 200_000) }
        try mac.syncWithMedia()

        phone.auth.endpoint = relay.endpoint
        relay.hold(.down, after: 150_000)
        let engine = phone.engine, request = phone.syncRequest(media: true)
        let response = try await engine.perform { try $0.syncCollection(request) }
        #expect(response.required == .noChanges)
        try await relay.waitUntilHolding()
        try await engine.performNow { try $0.abortMediaSync() }
        // The status call hands over the reason the media sync ended, once.
        var said: EngineError.Kind?
        let deadline = ContinuousClock.now + .seconds(10)
        while said == nil, ContinuousClock.now < deadline {
            do {
                guard try await engine.performNow({ try $0.mediaSyncStatus() }).active else { break }
                try await Task.sleep(for: .milliseconds(10))
            } catch {
                said = (error as? EngineError)?.kind
            }
        }
        #expect(said == .interrupted)
        relay.release()
        #expect(sent.keys.allSatisfy { phone.media($0) == nil })

        try phone.syncWithMedia()
        #expect(sent.allSatisfy { phone.media($0.key) == $0.value })
    }
}
#endif
