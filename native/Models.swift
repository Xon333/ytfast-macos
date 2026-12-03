import AppKit
import Darwin

struct Song: Codable, Equatable { var id: String; var title: String; var artist: String }
struct Profile: Codable, Equatable { var id: String; var label: String }
struct Row: Codable, Equatable {
    var title: String; var subtitle: String
    var play: String?; var browse: String?; var video: String?; var editable: String?
    var identity: String { browse ?? play ?? editable ?? title }
}
struct Page: Codable, Equatable {
    var key: String; var target: String; var title: String; var rows: [Row]
    var play: String?; var loading: Bool; var more: Bool; var message: String?
}
struct SetupError: Codable, Equatable {
    let tool: String
    let message: String
    let command: String
}

enum PlaybackAction {
    case play, pause, cancelStart, cancelRecovery
    var title: String {
        switch self {
        case .play: return "Play"
        case .pause: return "Pause"
        case .cancelStart: return "Cancel loading"
        case .cancelRecovery: return "Cancel recovery"
        }
    }
    var symbol: String {
        switch self {
        case .play: return "play.fill"
        case .pause: return "pause.fill"
        case .cancelStart, .cancelRecovery: return "stop.fill"
        }
    }
}

struct State: Codable, Equatable {
    var track: Song?; var playing = false; var loading = false
    var playback_phase: String?; var playback_error: String?; var setup_error: SetupError?
    var position = 0.0; var duration = 0.0; var volume = 70.0; var shuffle = false; var normalize = true
    var format: String?; var source: String?; var signed_in = false; var account_checking = true; var account_unverified = false
    var account = "Connecting…"; var profiles: [Profile] = []; var profile: String?
    var pages: [Page]?; var notice: String?; var error: String?
    var adding = false; var show = false; var quit = false
    var pending_selection: Bool?
    var canPlay: Bool { track != nil || loading || pending_selection == true }

    var playbackDisplay: (status: String, action: PlaybackAction) {
        if loading {
            switch playback_phase {
            case "recovering": return ("Resuming…", .cancelRecovery)
            case "offline": return ("Waiting for network", .cancelRecovery)
            case "buffering": return ("Buffering…", .pause)
            case "seeking": return ("Seeking…", .pause)
            default: return ("Starting…", .cancelStart)
            }
        }
        if setup_error != nil { return ("Setup needed", .play) }
        if playback_error != nil { return ("Playback stopped", .play) }
        if playing { return ("Playing", .pause) }
        return (canPlay ? "Paused" : "", .play)
    }
}

protocol PlayerAPI {
    func send(_ action: [String: Any], completion: @escaping (State?) -> Void)
    func stop()
}

func consume(_ pointer: UnsafeMutablePointer<CChar>?) -> Data {
    guard let pointer else { return Data() }
    return Data(bytesNoCopy: pointer, count: strlen(pointer), deallocator: .custom { bytes, _ in
        ytfast_free(bytes.assumingMemoryBound(to: CChar.self))
    })
}

final class CoreAPI: PlayerAPI {
    private let queue = DispatchQueue(label: "ytfast.native-bridge", qos: .userInitiated)
    private let decoder = JSONDecoder()
    private let call: (String) -> Data

    init(call: @escaping (String) -> Data = { text in text.withCString { consume(ytfast_call($0)) } }) {
        self.call = call
    }

    func start(onFailure: @escaping (String) -> Void) {
        queue.async {
            let data = consume(ytfast_start())
            let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard result?["ready"] as? Bool != true else { return }
            let message = result?["fatal"] as? String ?? "Could not initialize the player"
            onMainRunLoop { onFailure(message) }
        }
    }

    func send(_ action: [String: Any], completion: @escaping (State?) -> Void) {
        queue.async {
            let next = self.exchange(action)
            // AppKit may be in an event-tracking run loop during a drag.
            onMainRunLoop { completion(next) }
        }
    }

    private func exchange(_ action: [String: Any]) -> State? {
        guard let bytes = try? JSONSerialization.data(withJSONObject: action),
              let text = String(data: bytes, encoding: .utf8) else { return nil }
        let response = call(text)
        if let state = try? decoder.decode(State.self, from: response) { return state }
        if let error = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any] {
            fputs("YTfast: \(error["fatal"] as? String ?? "Invalid bridge response")\n", stderr)
        }
        return nil
    }

    func stop() { queue.sync { ytfast_stop() } }
}

func encodeTarget(_ kind: String, _ values: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [kind: values], options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
}
func browseTarget(_ id: String) -> String { encodeTarget("Browse", ["id": id, "params": NSNull()]) }
let playlistID = "FEmusic_liked_playlists"
let playlistKey = "browse:\(playlistID):"

struct Location {
    var target: String; var key: String; var title: String
    var song: Song?; var scroll = NSPoint.zero
    // The request uses a normalized query; the editor/history keep exactly what
    // was typed. Neither transport updates nor debounce may rewrite that draft.
    var query = ""
    var searchText = ""
    var isSearch: Bool { key.hasPrefix("search:") }
    static func search() -> Location {
        let target = encodeTarget("Search", ["query": "", "params": NSNull()])
        return Location(target: target, key: "search::", title: "Search")
    }
    var libraryIndex: Int? {
        (0..<3).first { Location.library($0).key == key }
    }
    var identity: String { key + (song.map { ":add:\($0.id)" } ?? "") }
    static func library(_ index: Int) -> Location {
        let choices = [(playlistID, "Playlists"), ("FEmusic_liked_videos", "Liked Music"), ("FEmusic_liked_albums", "Albums")]
        let choice = choices[max(0, min(index, choices.count - 1))]
        return Location(target: browseTarget(choice.0), key: "browse:\(choice.0):", title: choice.1)
    }
    static func from(_ target: String, title: String) -> Location? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(target.utf8)) as? [String: Any] else { return nil }
        if let body = object["Browse"] as? [String: Any], let id = body["id"] as? String {
            return Location(target: target, key: "browse:\(id):\(body["params"] as? String ?? "")", title: title)
        }
        if let body = object["Search"] as? [String: Any], let query = body["query"] as? String {
            return Location(target: target, key: "search:\(query):\(body["params"] as? String ?? "")", title: title, query: query, searchText: query)
        }
        return nil
    }
}

final class RowActionBox: NSObject {
    let row: Row
    let operation: String
    let generation: Int
    init(_ row: Row, operation: String, generation: Int) {
        self.row = row; self.operation = operation; self.generation = generation
    }
}

func setText(_ label: NSTextField, _ value: String) {
    if label.stringValue != value { label.stringValue = value }
}
func timeLabel(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let value = max(0, Int(seconds))
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
        : String(format: "%d:%02d", value / 60, value % 60)
}
