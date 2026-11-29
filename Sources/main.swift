import AppKit
import CryptoKit
import Foundation

// MARK: - CLI Options

struct Options {
    var appPath: String = "/Applications/PikPak.app"
    var launch: Bool = false
    var force: Bool = false

    static func parse(_ args: [String]) -> Options {
        var opts = Options()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--app":
                guard i + 1 < args.count else {
                    fail("Missing path after --app")
                }
                opts.appPath = args[i + 1]
                i += 2
            case "--launch", "-l":
                opts.launch = true
                i += 1
            case "--force", "-f":
                opts.force = true
                i += 1
            case "--help", "-h":
                print("""
                PikPak Adaptive Dark Mode Patcher for macOS

                Usage: patch-pikpak-darkmode [options]
                  --app <path>    Path to PikPak.app (default: /Applications/PikPak.app)
                  --launch, -l    Launch PikPak after patching
                  --force, -f     Close running PikPak without prompting
                  --help, -h      Show this help message
                """)
                exit(0)
            default:
                fail("Unknown option: \(args[i])")
            }
        }
        return opts
    }
}

// MARK: - Helpers

func fail(_ message: String, code: Int32 = 1) -> Never {
    fputs("[ERROR] \(message)\n", stderr)
    exit(code)
}

func runCommand(_ executable: String, arguments: [String]) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    try proc.run()
    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    if proc.terminationStatus != 0 {
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        fail("Command failed (\(proc.terminationStatus)): \(executable) \(arguments.joined(separator: " "))\n\(out)\(err)", code: proc.terminationStatus)
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func runningPikPakApps(at appPath: String) -> [NSRunningApplication] {
    let targetURL = URL(fileURLWithPath: appPath).standardizedFileURL
    return NSWorkspace.shared.runningApplications.filter { app in
        app.bundleURL?.standardizedFileURL == targetURL
    }
}

func terminatePikPak(_ apps: [NSRunningApplication]) {
    print("[*] Terminating running PikPak instances...")
    for app in apps {
        app.terminate()
    }
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline && apps.contains(where: { !$0.isTerminated }) {
        Thread.sleep(forTimeInterval: 0.1)
    }
    for app in apps where !app.isTerminated {
        app.forceTerminate()
    }
    Thread.sleep(forTimeInterval: 0.4)
}

// MARK: - Pure Swift ASAR Archive

struct AsarArchive {
    private static let blockSize = 4 * 1024 * 1024

    private let rawData: Data
    private let payloadOffset: Int
    private var root: [String: Any]

    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url)
        guard data.count >= 16 else {
            throw NSError(domain: "AsarArchive", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid ASAR file (too small)."])
        }
        let headerSize = Int(data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self).littleEndian })
        let jsonLen = Int(data.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self).littleEndian })
        let payloadOffset = 8 + headerSize
        guard 16 + jsonLen <= data.count, payloadOffset <= data.count else {
            throw NSError(domain: "AsarArchive", code: 2, userInfo: [NSLocalizedDescriptionKey: "Corrupt ASAR header."])
        }
        let jsonData = data.subdata(in: 16..<(16 + jsonLen))
        guard let parsed = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw NSError(domain: "AsarArchive", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid ASAR JSON index."])
        }
        self.rawData = data
        self.payloadOffset = payloadOffset
        self.root = parsed
    }

    func fileData(at relativePath: String) -> Data? {
        let parts = relativePath.split(separator: "/").map(String.init)
        var current: [String: Any] = root
        for (idx, part) in parts.enumerated() {
            guard let files = current["files"] as? [String: Any],
                  let entry = files[part] as? [String: Any] else {
                return nil
            }
            if idx == parts.count - 1 {
                guard let size = entry["size"] as? Int,
                      let offsetStr = entry["offset"] as? String,
                      let offset = Int(offsetStr) else {
                    return nil
                }
                let start = payloadOffset + offset
                let end = start + size
                guard start >= payloadOffset, end <= rawData.count else { return nil }
                return rawData.subdata(in: start..<end)
            }
            current = entry
        }
        return nil
    }

    /// Writes a new ASAR archive with the supplied file overrides and returns the header JSON SHA-256 hash.
    func writePatched(to url: URL, overrides: [String: Data]) throws -> String {
        var payload = Data()
        let updatedRoot = try rebuildNode(root, prefix: "", overrides: overrides, payload: &payload)

        let jsonData = try JSONSerialization.data(
            withJSONObject: updatedRoot,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        let jsonLen = UInt32(jsonData.count)
        let alignedJsonLen = (jsonLen + 3) & ~3
        let paddingCount = Int(alignedJsonLen - jsonLen)

        var header = Data(capacity: 16 + Int(alignedJsonLen))
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        appendLE(4)
        appendLE(alignedJsonLen + 8)
        appendLE(alignedJsonLen + 4)
        appendLE(jsonLen)
        header.append(jsonData)
        if paddingCount > 0 {
            header.append(Data(repeating: 0, count: paddingCount))
        }

        var output = Data(capacity: header.count + payload.count)
        output.append(header)
        output.append(payload)
        try output.write(to: url, options: .atomic)

        return sha256Hex(jsonData)
    }

    private func rebuildNode(
        _ node: [String: Any],
        prefix: String,
        overrides: [String: Data],
        payload: inout Data
    ) throws -> [String: Any] {
        var updated = node
        guard var files = node["files"] as? [String: Any] else {
            return updated
        }

        // Insert any new override files targeting this directory
        for (path, data) in overrides {
            let dir = (path as NSString).deletingLastPathComponent
            let name = (path as NSString).lastPathComponent
            if dir == prefix && files[name] == nil {
                files[name] = makeFileEntry(data: data, offset: payload.count, executable: false)
                payload.append(data)
            }
        }

        for key in files.keys.sorted() {
            guard var entry = files[key] as? [String: Any] else { continue }
            let childPath = prefix.isEmpty ? key : "\(prefix)/\(key)"

            if entry["files"] != nil {
                entry = try rebuildNode(entry, prefix: childPath, overrides: overrides, payload: &payload)
            } else if entry["link"] != nil || (entry["unpacked"] as? Bool == true) {
                // Keep symlinks and unpacked native binaries untouched
            } else if let overrideData = overrides[childPath] {
                let executable = (entry["executable"] as? Bool) ?? false
                entry = makeFileEntry(data: overrideData, offset: payload.count, executable: executable)
                payload.append(overrideData)
            } else if let size = entry["size"] as? Int,
                      let offsetStr = entry["offset"] as? String,
                      let offset = Int(offsetStr) {
                let start = payloadOffset + offset
                let end = start + size
                guard start >= payloadOffset, end <= rawData.count else {
                    throw NSError(domain: "AsarArchive", code: 4, userInfo: [NSLocalizedDescriptionKey: "Out-of-bounds entry: \(childPath)"])
                }
                let fileBytes = rawData.subdata(in: start..<end)
                let newOffset = payload.count
                payload.append(fileBytes)
                entry["offset"] = String(newOffset)
            }

            files[key] = entry
        }

        updated["files"] = files
        return updated
    }

    private func makeFileEntry(data: Data, offset: Int, executable: Bool) -> [String: Any] {
        var blocks: [String] = []
        var cursor = 0
        while cursor < data.count {
            let end = min(cursor + Self.blockSize, data.count)
            blocks.append(sha256Hex(data.subdata(in: cursor..<end)))
            cursor = end
        }
        if blocks.isEmpty {
            blocks.append(sha256Hex(Data()))
        }

        var entry: [String: Any] = [
            "size": data.count,
            "offset": String(offset),
            "integrity": [
                "algorithm": "SHA256",
                "hash": sha256Hex(data),
                "blockSize": Self.blockSize,
                "blocks": blocks
            ] as [String: Any]
        ]
        if executable {
            entry["executable"] = true
        }
        return entry
    }
}

// MARK: - Content Patchers

func patchRendererHTML(_ content: String) -> String {
    var updated = content

    let darkCSS = """

      @media (prefers-color-scheme: dark) {
        html, body {
          background-color: #181a1b !important;
          color: #e8e6e3 !important;
        }
        #initial-loading svg path[fill="#E1E5EB"] {
          fill: #2a2e33 !important;
        }
      }
    """

    if !updated.contains("@media (prefers-color-scheme: dark)"),
       let range = updated.range(of: "</style>") {
        updated.replaceSubrange(range, with: darkCSS + "\n    </style>")
    }

    let drScript = """
<script src="./darkreader.js"></script><script>
(function() {
  function initAdaptiveDark() {
    var dr = window.DarkReader;
    if (!dr && typeof require === "function") {
      try { dr = require("./darkreader.js"); } catch(e) {}
    }
    if (!dr) {
      console.warn("[AdaptiveDark] DarkReader not loaded");
      return;
    }
    try {
      if (typeof dr.setFetchMethod === "function") {
        dr.setFetchMethod(window.fetch);
      }
      dr.auto({
        brightness: 100,
        contrast: 92,
        sepia: 0
      }, {
        css: `
          html, body {
            background-color: #181a1b !important;
          }
          img, video, canvas, svg image {
            filter: none !important;
          }
          #initial-loading svg {
            filter: none !important;
          }
          .el-dialog, .el-popper, .el-dropdown-menu, .el-message-box {
            background-color: #212426 !important;
            border-color: #383d40 !important;
          }
          ::-webkit-scrollbar-thumb {
            background-color: rgba(255, 255, 255, 0.2) !important;
          }
          ::-webkit-scrollbar-thumb:hover {
            background-color: rgba(255, 255, 255, 0.35) !important;
          }
          ::-webkit-scrollbar-track {
            background-color: transparent !important;
          }
        `
      });
      console.log("[AdaptiveDark] DarkReader auto initialized successfully");
    } catch(err) {
      console.error("[AdaptiveDark] Init error:", err);
    }
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initAdaptiveDark);
  } else {
    initAdaptiveDark();
  }
})();
</script>
"""

    if !updated.contains("darkreader.js") {
        if let range = updated.range(of: "<title>PikPak</title>") {
            updated.replaceSubrange(range, with: "<title>PikPak</title>" + drScript)
        } else if let range = updated.range(of: "</head>") {
            updated.replaceSubrange(range, with: drScript + "</head>")
        }
    }

    return updated
}

func patchLoadingHTML(_ content: String) -> String {
    guard !content.contains("@media (prefers-color-scheme: dark)"),
          let range = content.range(of: "</style>") else {
        return content
    }
    let darkLoadingStyle = """

    @media (prefers-color-scheme: dark) {
      #app {
        background: #181a1b !important;
      }
    }
    """
    var updated = content
    updated.replaceSubrange(range, with: darkLoadingStyle + "</style>")
    return updated
}

private let bgColorRegex = try! NSRegularExpression(pattern: #"backgroundColor:\s*['"]#(?:fff|ffffff)['"]"#)

func patchMainProcess(_ content: String) -> String {
    let range = NSRange(content.startIndex..., in: content)
    var updated = bgColorRegex.stringByReplacingMatches(
        in: content,
        options: [],
        range: range,
        withTemplate: ##"backgroundColor:(require("electron").nativeTheme?.shouldUseDarkColors?"#181a1b":"#ffffff")"##
    )

    let marker = "/* PIKPAK_ADAPTIVE_DARK_MODE */"
    if !updated.contains(marker) {
        updated += """

        \(marker)
        ;(()=>{
          try {
            const { nativeTheme, BrowserWindow } = require("electron");
            if (nativeTheme) {
              nativeTheme.themeSource = "system";
              nativeTheme.on("updated", () => {
                try {
                  BrowserWindow.getAllWindows().forEach(w => {
                    try {
                      if (!w.isDestroyed()) {
                        w.setBackgroundColor(nativeTheme.shouldUseDarkColors ? "#181a1b" : "#ffffff");
                      }
                    } catch(e) {}
                  });
                } catch(e) {}
              });
            }
          } catch(e) {}
        })();
        """
    }
    return updated
}

func updateInfoPlistHash(at plistURL: URL, newHash: String) throws {
    let data = try Data(contentsOf: plistURL)
    var format = PropertyListSerialization.PropertyListFormat.xml
    guard var plist = try PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: &format) as? [String: Any],
          var integrity = plist["ElectronAsarIntegrity"] as? [String: Any],
          var asarEntry = integrity["Resources/app.asar"] as? [String: Any] else {
        throw NSError(domain: "PikPakDarkMode", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not locate ElectronAsarIntegrity.Resources/app.asar in Info.plist"])
    }
    asarEntry["hash"] = newHash
    integrity["Resources/app.asar"] = asarEntry
    plist["ElectronAsarIntegrity"] = integrity

    let updatedData = try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0)
    try updatedData.write(to: plistURL, options: .atomic)
}

// MARK: - Main

do {
    let opts = Options.parse(CommandLine.arguments)
    let appURL = URL(fileURLWithPath: opts.appPath).standardizedFileURL
    let appPath = appURL.path
    let fm = FileManager.default

    guard fm.fileExists(atPath: appPath) else {
        fail("PikPak.app not found at: \(appPath)")
    }

    let contentsURL = appURL.appendingPathComponent("Contents")
    let resourcesURL = contentsURL.appendingPathComponent("Resources")
    let appAsarURL = resourcesURL.appendingPathComponent("app.asar")
    let infoPlistURL = contentsURL.appendingPathComponent("Info.plist")

    guard fm.fileExists(atPath: appAsarURL.path), fm.fileExists(atPath: infoPlistURL.path) else {
        fail("Invalid app bundle structure at: \(appPath)")
    }

    let running = runningPikPakApps(at: appPath)
    if !running.isEmpty {
        if !opts.force {
            print("[!] PikPak is currently running.")
            print("    Close PikPak to continue patching? [y/N]: ", terminator: "")
            let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard answer == "y" || answer == "yes" else {
                print("Aborted.")
                exit(0)
            }
        }
        terminatePikPak(running)
    }

    print("[*] Starting adaptive dark mode patch for: \(appPath)")

    let originalAsarBackup = resourcesURL.appendingPathComponent("app.asar.original")
    if !fm.fileExists(atPath: originalAsarBackup.path) {
        print("[*] Creating permanent original backup (app.asar.original)...")
        try fm.copyItem(at: appAsarURL, to: originalAsarBackup)
    }

    let originalPlistBackup = contentsURL.appendingPathComponent("Info.plist.original")
    if !fm.fileExists(atPath: originalPlistBackup.path) {
        print("[*] Creating permanent original backup (Info.plist.original)...")
        try fm.copyItem(at: infoPlistURL, to: originalPlistBackup)
    }

    print("[*] Reading app.asar...")
    let archive = try AsarArchive(contentsOf: appAsarURL)
    var overrides: [String: Data] = [
        "dist/renderer-process/darkreader.js": try DarkReaderPayload.javascriptData()
    ]

    if let indexData = archive.fileData(at: "dist/renderer-process/index.html"),
       let indexHTML = String(data: indexData, encoding: .utf8) {
        print("[*] Patching renderer index.html...")
        overrides["dist/renderer-process/index.html"] = Data(patchRendererHTML(indexHTML).utf8)
    }

    if let loadingData = archive.fileData(at: "dist/renderer-process/static/loading.html"),
       let loadingHTML = String(data: loadingData, encoding: .utf8) {
        overrides["dist/renderer-process/static/loading.html"] = Data(patchLoadingHTML(loadingHTML).utf8)
    }

    if let mainData = archive.fileData(at: "dist/main-process/index.js"),
       let mainJS = String(data: mainData, encoding: .utf8) {
        print("[*] Patching main-process index.js...")
        overrides["dist/main-process/index.js"] = Data(patchMainProcess(mainJS).utf8)
    }

    print("[*] Writing patched app.asar & computing SHA-256 integrity hash...")
    let newHash = try archive.writePatched(to: appAsarURL, overrides: overrides)
    print("    New Hash: \(newHash)")

    print("[*] Updating ElectronAsarIntegrity in Info.plist...")
    try updateInfoPlistHash(at: infoPlistURL, newHash: newHash)

    print("[*] Clearing quarantine attributes...")
    try runCommand("/usr/bin/xattr", arguments: ["-cr", appPath])

    print("[*] Re-signing app bundle (ad-hoc codesign)...")
    try runCommand("/usr/bin/codesign", arguments: ["--force", "--deep", "--sign", "-", appPath])

    print("[*] Verifying signature...")
    try runCommand("/usr/bin/codesign", arguments: ["-v", appPath])

    print("\n[SUCCESS] PikPak has been successfully patched with Adaptive Dark Mode!")

    if opts.launch {
        print("[*] Launching PikPak...")
        try runCommand("/usr/bin/open", arguments: ["-a", appPath])
    }
} catch {
    fail(error.localizedDescription)
}
