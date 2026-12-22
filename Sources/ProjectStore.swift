import Foundation
import Combine

/// A place in Claude Desktop that a link can open: a Claude Code project, a thread in one, or a chat.
struct ClaudePlace: Codable, Hashable {
    enum Kind: String, Codable { case project, thread, chat }
    var kind: Kind
    /// Project ("chan_…") for projects and threads; nil for chats.
    var projectID: String?
    /// Thread ("cmsg_…" / "session_…") or chat (UUID); nil for projects.
    var itemID: String?

    /// Understands links copied from Claude (https://claude.ai/…), claude:// links, and the paths Desktop
    /// keeps in its own history (/epitaxy/project/…).
    init?(link: String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: text) else { return nil }
        if let host = c.host?.lowercased() {
            guard host == "claude.ai" || host.hasSuffix(".claude.ai"),
                  ["https", "claude"].contains(c.scheme?.lowercased() ?? "") else { return nil }
        } else if !text.hasPrefix("/") { return nil }

        let parts = c.path.split(separator: "/").map(String.init)
        if parts.count == 3, ["code", "epitaxy"].contains(parts[0]), parts[1] == "project",
           Self.matches(parts[2], "^chan_\\w{6,120}$") {
            projectID = parts[2]
            let thread = c.queryItems?.first { $0.name == "thread" }?.value
            if let thread, Self.matches(thread, "^(cmsg|session|ses|cse)_\\w{6,120}$"), !thread.hasPrefix("cmsg_pending_") {
                kind = .thread; itemID = thread
            } else {
                kind = .project
            }
        } else if parts.count == 2, parts[0] == "chat", UUID(uuidString: parts[1]) != nil {
            kind = .chat; itemID = parts[1].lowercased()
        } else {
            return nil
        }
    }

    init(project: String) { kind = .project; projectID = project }

    /// The link Claude Desktop opens. Same form as the web address, with the claude:// scheme.
    var url: URL {
        switch kind {
        case .project: return URL(string: "claude://claude.ai/code/project/\(projectID ?? "")")!
        case .thread: return URL(string: "claude://claude.ai/code/project/\(projectID ?? "")?thread=\(itemID ?? "")")!
        case .chat: return URL(string: "claude://claude.ai/chat/\(itemID ?? "")")!
        }
    }

    var symbol: String {
        switch kind {
        case .project: return "square.stack.3d.up"
        case .thread: return "bubble.left.and.text.bubble.right"
        case .chat: return "message"
        }
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) == s.startIndex..<s.endIndex
    }
}

/// A place seen in a login's Claude Desktop, with the title Claude showed for it.
struct SeenPlace: Codable, Hashable {
    var place: ClaudePlace
    var title: String
    /// The project's name, for threads.
    var projectTitle: String?
    var lastOpened: Date
}

/// A project with the threads seen in it, for the menu.
struct ProjectGroup: Identifiable {
    let id: String
    var title: String
    var threads: [SeenPlace]
    var lastOpened: Date
    var place: ClaudePlace { ClaudePlace(project: id) }
}

/// Projects, threads and chats each login opened recently.
///
/// Claude Desktop keeps a short "recently opened" list (its last 30 places, with titles) in its own Local
/// Storage. Clauncher reads that one entry, read-only, and remembers what it has seen, so the menu still
/// knows a project after it drops off Claude's list. Nothing is fetched from claude.ai, and no sign-in
/// token or conversation text is read.
final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()

    /// Seen places per login, newest first.
    @Published private(set) var places: [UUID: [SeenPlace]] = [:]

    private let queue = DispatchQueue(label: "ai.antcodelabs.projects", qos: .utility)
    /// Remembered places by Desktop data folder. Only touched on `queue`.
    private var memory: [String: [SeenPlace]] = [:]
    private var loaded = false
    private var stamps: [String: String] = [:]
    private var timer: Timer?

    private static let keepDays = 60.0
    private static let keepCount = 200

    private var fileURL: URL {
        ConfigStore.shared.fileURL.deletingLastPathComponent().appendingPathComponent("projects.json")
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh(completion: (() -> Void)? = nil) {
        let accounts = ConfigStore.shared.config.accounts
        queue.async { [weak self] in
            guard let self else { return }
            self.loadOnce()
            var changed = false
            for dir in Set(accounts.map(\.resolvedDataDir)) {
                let stamp = Self.stamp(dir)
                if self.stamps[dir] == stamp { continue }     // Claude hasn't written since the last look
                self.stamps[dir] = stamp
                let merged = Self.merge(Self.history(dataDir: dir), into: self.memory[dir] ?? [])
                if merged != self.memory[dir] ?? [] { self.memory[dir] = merged; changed = true }
            }
            if changed { self.save() }
            let result = Dictionary(accounts.map { ($0.id, self.memory[$0.resolvedDataDir] ?? []) },
                                    uniquingKeysWith: { a, _ in a })
            DispatchQueue.main.async {
                if self.places != result { self.places = result }
                completion?()
            }
        }
    }

    /// The login's projects, most recently used first, each with its threads.
    func projects(_ account: Account) -> [ProjectGroup] { Self.group(places[account.id] ?? []) }

    func chats(_ account: Account) -> [SeenPlace] { (places[account.id] ?? []).filter { $0.place.kind == .chat } }

    func title(of place: ClaudePlace, in account: Account) -> String? {
        if place.kind == .project { return projects(account).first { $0.id == place.projectID }?.title }
        return places[account.id]?.first { $0.place == place }?.title
    }

    static func group(_ seen: [SeenPlace]) -> [ProjectGroup] {
        var groups: [String: ProjectGroup] = [:]
        for s in seen.sorted(by: { $0.lastOpened > $1.lastOpened }) {
            guard let id = s.place.projectID else { continue }
            var g = groups[id] ?? ProjectGroup(id: id, title: "", threads: [], lastOpened: s.lastOpened)
            if s.place.kind == .project { g.title = s.title } else {
                g.threads.append(s)
                if g.title.isEmpty, let p = s.projectTitle { g.title = p }
            }
            groups[id] = g
        }
        return groups.values.map { g in
            var g = g
            if g.title.isEmpty { g.title = "Project" }
            return g
        }.sorted { $0.lastOpened > $1.lastOpened }
    }

    // MARK: Claude's own list

    private static func localStorage(_ dataDir: String) -> URL {
        URL(fileURLWithPath: dataDir).appendingPathComponent("Local Storage/leveldb")
    }

    /// Changes whenever Claude adds to or rewrites its storage files.
    private static func stamp(_ dataDir: String) -> String {
        let dir = localStorage(dataDir)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { ["ldb", "log"].contains($0.pathExtension) }
            .map { "\($0.lastPathComponent):\((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)" }
            .sorted().joined(separator: ",")
    }

    static func history(dataDir: String) -> [SeenPlace] {
        // Chromium's key: "_" + origin + NUL + 0x01 (Latin-1) + name. One entry per account and organisation.
        let prefix = Array("_https://claude.ai".utf8) + [0, 1] + Array("cmdk-navigation-history:".utf8)
        var out: [SeenPlace] = []
        for value in LevelDB.values(in: localStorage(dataDir), prefix: prefix).values {
            guard let encoding = value.first else { continue }
            let body = Data(value.dropFirst())
            guard let text = String(data: body, encoding: encoding == 0 ? .utf16LittleEndian : .isoLatin1),
                  let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] else { continue }
            for e in list {
                guard let href = e["href"] as? String, let place = ClaudePlace(link: href),
                      let title = (e["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      let at = e["at"] as? Double else { continue }
                out.append(SeenPlace(place: place, title: title,
                                     projectTitle: place.kind == .thread ? parentName(e["parent"]) : nil,
                                     lastOpened: Date(timeIntervalSince1970: at / 1000)))
            }
        }
        return out
    }

    private static func parentName(_ parent: Any?) -> String? {
        let name = (parent as? String) ?? (parent as? [String: Any])?["title"] as? String
        return name.flatMap { $0.isEmpty || $0.hasPrefix("chan_") ? nil : $0 }
    }

    // MARK: Memory

    static func merge(_ fresh: [SeenPlace], into old: [SeenPlace], now: Date = Date()) -> [SeenPlace] {
        var all = Dictionary(old.map { ($0.place, $0) }, uniquingKeysWith: { a, b in a.lastOpened > b.lastOpened ? a : b })
        for f in fresh {
            if let o = all[f.place], o.lastOpened > f.lastOpened { continue }
            var f = f
            if f.projectTitle == nil { f.projectTitle = all[f.place]?.projectTitle }
            all[f.place] = f
        }
        let cutoff = now.addingTimeInterval(-keepDays * 86400)
        return Array(all.values.filter { $0.lastOpened >= cutoff }
            .sorted { $0.lastOpened != $1.lastOpened ? $0.lastOpened > $1.lastOpened : $0.title < $1.title }
            .prefix(keepCount))
    }

    private func loadOnce() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: [SeenPlace]].self, from: data) { memory = saved }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(memory) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
