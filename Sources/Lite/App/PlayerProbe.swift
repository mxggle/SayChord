import AppKit

/// Query only the process selected by Now Playing. No track information goes to disk or the recognizer.
final class PlayerProbe {
    private let pid: pid_t
    private let bundle: String
    private let browser: BrowserPlayback?

    init(pid: pid_t, bundle: String) {
        self.pid = pid
        self.bundle = bundle
        browser = BrowserPlayback.supports(bundle) ? BrowserPlayback(pid: pid) : nil
    }

    func read() -> PlaybackSnapshot? {
        switch bundle {
        case "com.apple.Music", "com.spotify.client":
            guard let state = get("pPlS")?.enumCodeValue else { return nil }
            guard state == code("kPSP") || state == code("kPSp") else {
                return PlaybackSnapshot(track: "", playing: false)
            }
            let track = property("pTrk")
            let key = bundle == "com.apple.Music" ? "pPIS" : "ID  "
            guard let id = get(key, of: track)?.stringValue, !id.isEmpty else { return nil }
            return PlaybackSnapshot(track: id, playing: state == code("kPSP"), position: get("pPos")?.doubleValue)
        case "org.videolan.vlc":
            guard let playing = get("AAPL")?.booleanValue, let path = get("AAPA")?.stringValue, !path.isEmpty else { return nil }
            return PlaybackSnapshot(track: path, playing: playing, position: get("AACT")?.doubleValue)
        case "com.apple.QuickTimePlayerX":
            guard let doc = specifier("docu", form: "indx", key: AE(int32: 1), of: nil),
                  let playing = get("play", of: doc)?.booleanValue,
                  let file = get("file", of: doc)?.fileURLValue else { return nil }
            return PlaybackSnapshot(track: file.absoluteString, playing: playing, position: get("time", of: doc)?.doubleValue)
        default: return browser?.read()
        }
    }

    // Apple events target a PID so querying state never launches a player that the user quit.
    private typealias AE = NSAppleEventDescriptor

    private func code(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func specifier(_ type: String, form: String, key: AE, of container: AE?) -> AE? {
        let record = AE.record()
        record.setDescriptor(AE(typeCode: code(type)), forKeyword: code("want"))
        record.setDescriptor(AE(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(key, forKeyword: code("seld"))
        record.setDescriptor(container ?? AE.null(), forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj "))
    }

    private func property(_ key: String, of container: AE? = nil) -> AE? {
        specifier("prop", form: "prop", key: AE(typeCode: code(key)), of: container)
    }

    private func get(_ key: String, of container: AE? = nil) -> AE? {
        guard let object = property(key, of: container) else { return nil }
        let event = AE(eventClass: code("core"), eventID: code("getd"), targetDescriptor: AE(processIdentifier: pid),
                       returnID: -1, transactionID: 0)
        event.setParam(object, forKeyword: code("----"))
        guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.3),
              (reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0) == 0,
              let value = reply.paramDescriptor(forKeyword: code("----")),
              value.descriptorType != code("null"), value.typeCodeValue != code("msng") else { return nil }
        return value
    }
}
