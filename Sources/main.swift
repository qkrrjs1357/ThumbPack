import Cocoa

// MARK: - 오류 타입
enum PackError: LocalizedError {
    case msg(String)
    var errorDescription: String? {
        switch self {
        case .msg(let s): return s
        }
    }
}

// MARK: - 도구 실행
func runTool(_ exe: String, _ args: [String], cwd: URL? = nil, okStatuses: [Int32] = [0], stdinFile: URL? = nil) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    if let c = cwd { p.currentDirectoryURL = c }
    let errPipe = Pipe()
    if let sf = stdinFile {
        p.standardInput = try FileHandle(forReadingFrom: sf)
    } else {
        p.standardInput = FileHandle.nullDevice
    }
    p.standardError = errPipe
    p.standardOutput = FileHandle.nullDevice

    // stderr를 실행 중에 계속 비워 줘야 출력이 많을 때 멈추지 않음
    var errData = Data()
    let lock = NSLock()
    errPipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        lock.lock()
        if errData.count < 4000 { errData.append(d) }
        lock.unlock()
    }
    try p.run()
    p.waitUntilExit()
    errPipe.fileHandleForReading.readabilityHandler = nil

    if !okStatuses.contains(p.terminationStatus) {
        lock.lock()
        let msg = String(data: errData, encoding: .utf8) ?? ""
        lock.unlock()
        throw PackError.msg("\((exe as NSString).lastPathComponent) 실패(\(p.terminationStatus)) \(msg.prefix(200))")
    }
}

func findFFmpeg() -> String? {
    let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
    for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
        return c
    }
    return nil
}

// MARK: - 이름이 적힌 썸네일 이미지(640x360 PNG)
func makeThumbPNG(text: String, to url: URL) throws {
    let w = 640, h = 360
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw PackError.msg("이미지 생성 실패") }

    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw PackError.msg("그래픽 컨텍스트 생성 실패")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx

    NSColor.black.setFill()
    NSRect(x: 0, y: 0, width: w, height: h).fill()

    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = .byCharWrapping

    let maxW: CGFloat = 580
    let maxH: CGFloat = 300
    var size: CGFloat = 52
    var attr = NSAttributedString(string: text)
    var bound = NSRect.zero

    while true {
        attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .bold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ])
        bound = attr.boundingRect(
            with: NSSize(width: maxW, height: 10000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        if bound.height <= maxH || size <= 16 { break }
        size -= 2
    }

    let drawH = ceil(bound.height)
    let drawRect = NSRect(x: 30, y: (CGFloat(h) - drawH) / 2, width: maxW, height: drawH)
    attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw PackError.msg("PNG 변환 실패")
    }
    try png.write(to: url)
}

// 업데이트를 확인할 GitHub 저장소 (Releases의 최신 zip을 받아 설치)
let repoSlug = "qkrrjs1357/ThumbPack"

// MARK: - 큰 파일 분할 (설정한 크기 이상이면 그 크기 이하의 mp4 여러 개로)

// zip 데이터를 설정 크기 이하로 잘라 "이름.part1.mp4, 이름.part2.mp4 …" 로 만든다.
// 각 조각 앞에는 같은 더미 mp4가 붙는다.
func writeSplitParts(dummy: URL, zip: URL, name: String, outParent: URL, maxPart: Int64,
                     progress: ((Double) -> Void)?) throws {
    let fm = FileManager.default
    let dData = try Data(contentsOf: dummy)
    let payloadMax = maxPart - Int64(dData.count)
    let total = ((try fm.attributesOfItem(atPath: zip.path))[.size] as? NSNumber)?.int64Value ?? 0

    var base = name
    var n = 2
    while fm.fileExists(atPath: outParent.appendingPathComponent("\(base).part1.mp4").path) {
        base = "\(name) \(n)"
        n += 1
    }

    let zHandle = try FileHandle(forReadingFrom: zip)
    var outH: FileHandle? = nil
    var created: [URL] = []
    var written: Int64 = 0
    do {
        var part = 1
        var remaining = total
        while remaining > 0 {
            let out = outParent.appendingPathComponent("\(base).part\(part).mp4")
            fm.createFile(atPath: out.path, contents: nil)
            created.append(out)
            let h = try FileHandle(forWritingTo: out)
            outH = h
            try h.write(contentsOf: dData)

            var left = min(payloadMax, remaining)
            remaining -= left
            while left > 0 {
                let want = Int(min(left, 8 * 1024 * 1024))
                guard let chunk = try zHandle.read(upToCount: want), !chunk.isEmpty else {
                    throw PackError.msg("압축 파일을 읽는 중 끝에 도달했어요")
                }
                try h.write(contentsOf: chunk)
                left -= Int64(chunk.count)
                written += Int64(chunk.count)
                progress?(0.80 + 0.20 * min(1.0, Double(written) / Double(max(total, 1))))
            }
            try h.close()
            outH = nil
            part += 1
        }
        try zHandle.close()
    } catch {
        try? outH?.close()
        try? zHandle.close()
        for u in created { try? fm.removeItem(at: u) }
        throw error
    }
}

// MARK: - 한 개 항목 처리: 이미지 -> 더미 mp4 -> zip -> cat
func makeDummyMP4(ffmpeg: String, label: String, png: URL, dummy: URL) throws {
    try makeThumbPNG(text: label, to: png)
    try? FileManager.default.removeItem(at: dummy)
    try runTool(ffmpeg, [
        "-nostdin", "-y", "-loglevel", "error",
        "-loop", "1", "-i", png.path,
        "-t", "1",
        "-c:v", "libx264", "-pix_fmt", "yuv420p",
        dummy.path
    ])
}

// 더미 mp4 뒤에 zip을 이어 붙여 out 파일을 만든다 (cat과 동일)
func writeMP4(dummy: URL, zip: URL, to out: URL, progress: ((Double) -> Void)? = nil) throws {
    let fm = FileManager.default
    fm.createFile(atPath: out.path, contents: nil)
    let outH = try FileHandle(forWritingTo: out)
    do {
        let dHandle = try FileHandle(forReadingFrom: dummy)
        let dData = dHandle.readDataToEndOfFile()
        try dHandle.close()
        try outH.write(contentsOf: dData)

        let attrs = try fm.attributesOfItem(atPath: zip.path)
        let zipSize = max(1.0, (attrs[.size] as? NSNumber)?.doubleValue ?? 1.0)
        var written = 0.0
        let zHandle = try FileHandle(forReadingFrom: zip)
        while true {
            guard let chunk = try zHandle.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { break }
            try outH.write(contentsOf: chunk)
            written += Double(chunk.count)
            progress?(min(1.0, written / zipSize))
        }
        try zHandle.close()
        try outH.close()
    } catch {
        try? outH.close()
        try? fm.removeItem(at: out)
        throw error
    }
}

// 항목 안의 일반 파일 목록(상대경로, 크기). 폴더면 안쪽 전부.
func collectFiles(_ item: URL) -> [(rel: String, size: Int64)] {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    fm.fileExists(atPath: item.path, isDirectory: &isDir)
    let top = item.lastPathComponent
    if !isDir.boolValue {
        let s = ((try? fm.attributesOfItem(atPath: item.path))?[.size] as? NSNumber)?.int64Value ?? 0
        return [(top, s)]
    }
    var result: [(String, Int64)] = []
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    if let e = fm.enumerator(at: item, includingPropertiesForKeys: keys, options: []) {
        for case let u as URL in e {
            if u.lastPathComponent == ".DS_Store" { continue }
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let rel = top + String(u.path.dropFirst(item.path.count))
            result.append((rel, Int64(v.fileSize ?? 0)))
        }
    }
    return result.sorted { $0.0 < $1.0 }
}

func packItem(_ item: URL, thumbText: String?, prefix: String = "", suffix: String = "",
              destDir: URL?, maxPart: Int64?, progress: ((Double) -> Void)? = nil) throws {
    let fm = FileManager.default
    let name = item.lastPathComponent
    let parent = item.deletingLastPathComponent()

    guard let ffmpeg = findFFmpeg() else {
        throw PackError.msg("ffmpeg를 찾을 수 없음 (brew install ffmpeg)")
    }

    let tmp = fm.temporaryDirectory.appendingPathComponent("thumbpack-" + UUID().uuidString)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }

    let png = tmp.appendingPathComponent("t.png")
    let dummy = tmp.appendingPathComponent("d.mp4")
    let zip = tmp.appendingPathComponent("a.zip")

    // 썸네일 글 = 앞에 붙일 글 + (직접 입력한 글 또는 파일/폴더 이름) + 뒤에 붙일 글
    let label = prefix + (thumbText ?? name) + suffix

    let outParent = destDir ?? parent
    if destDir != nil {
        try fm.createDirectory(at: outParent, withIntermediateDirectories: true)
    }

    // ── 설정 크기 이상: 파일을 묶음으로 나눠 "각자 완전한 zip"인 mp4 여러 개로 만든다.
    //    (각 mp4는 따로따로 일반 압축 해제 프로그램으로 풀린다)
    let files = collectFiles(item)
    let total = files.reduce(Int64(0)) { $0 + $1.size }
    // 묶음 하나의 파일 크기 합 한도 (압축·더미 영상 여유분을 뺀다)
    let budget: Int64 = (maxPart ?? Int64.max) - 150_000_000
    if let maxPart = maxPart, total >= maxPart, budget > 0, !files.contains(where: { $0.size > budget }) {
        var groups: [[String]] = [[]]
        var cur: Int64 = 0
        for f in files {
            if cur + f.size > budget && !groups[groups.count - 1].isEmpty {
                groups.append([])
                cur = 0
            }
            groups[groups.count - 1].append(f.rel)
            cur += f.size
        }
        let n = groups.count

        var base = name
        var k = 2
        while fm.fileExists(atPath: outParent.appendingPathComponent("\(base)_1of\(n).mp4").path) {
            base = "\(name) \(k)"
            k += 1
        }

        var created: [URL] = []
        do {
            for (i, g) in groups.enumerated() {
                let share = 1.0 / Double(n)
                let startFrac = Double(i) * share
                try makeDummyMP4(ffmpeg: ffmpeg, label: label + "\n(\(i + 1)/\(n))", png: png, dummy: dummy)
                progress?(startFrac + share * 0.05)

                let list = tmp.appendingPathComponent("list.txt")
                try (g.joined(separator: "\n") + "\n").write(to: list, atomically: true, encoding: .utf8)
                try? fm.removeItem(at: zip)
                try runTool("/usr/bin/zip", ["-q", zip.path, "-@"], cwd: parent, stdinFile: list)
                progress?(startFrac + share * 0.80)

                let dSize = ((try fm.attributesOfItem(atPath: dummy.path))[.size] as? NSNumber)?.int64Value ?? 0
                let zSize = ((try fm.attributesOfItem(atPath: zip.path))[.size] as? NSNumber)?.int64Value ?? 0
                if dSize + zSize > maxPart {
                    throw PackError.msg("묶음 \(i + 1)이 설정 크기를 넘었어요")
                }

                let out = outParent.appendingPathComponent("\(base)_\(i + 1)of\(n).mp4")
                created.append(out)
                try writeMP4(dummy: dummy, zip: zip, to: out) { f in
                    progress?(startFrac + share * (0.80 + 0.20 * f))
                }
            }
        } catch {
            for u in created { try? fm.removeItem(at: u) }
            throw error
        }
        return
    }

    // ── 일반(설정 크기 미만 또는 분할 안 함): mp4 하나
    try makeDummyMP4(ffmpeg: ffmpeg, label: label, png: png, dummy: dummy)
    progress?(0.20)

    try runTool("/usr/bin/zip", ["-r", "-q", zip.path, name, "-x", "*.DS_Store"], cwd: parent)
    progress?(0.80)

    // 설정 크기보다 큰 파일 하나가 있어 묶음으로 못 나누는 경우의 마지막 수단:
    // zip 바이트를 잘라 .partN.mp4 로 (이 경우 ThumbPack의 UNZIP으로만 풀 수 있음)
    let zipBytes = ((try fm.attributesOfItem(atPath: zip.path))[.size] as? NSNumber)?.int64Value ?? 0
    if let maxPart = maxPart, zipBytes >= maxPart {
        try writeSplitParts(dummy: dummy, zip: zip, name: name, outParent: outParent, maxPart: maxPart, progress: progress)
        return
    }

    var out = outParent.appendingPathComponent(name + ".mp4")
    var n = 2
    while fm.fileExists(atPath: out.path) {
        out = outParent.appendingPathComponent("\(name) \(n).mp4")
        n += 1
    }
    try writeMP4(dummy: dummy, zip: zip, to: out) { f in progress?(0.80 + 0.20 * f) }
}


// MARK: - UNZIP: mp4 뒤에 붙은 zip 풀기
// mp4 한 개를 같은 위치의 "restored" 폴더에 풉니다. (이미 있는 파일은 덮어쓰지 않음)
func unzipOne(_ file: URL, into outDir: URL) throws {
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    do {
        // 사진/영상 뒤에 붙인 zip은 "앞에 여분 바이트" 경고(종료코드 1)가 정상입니다.
        try runTool("/usr/bin/unzip", ["-q", "-n", file.path, "-d", outDir.path], okStatuses: [0, 1])
    } catch {
        throw PackError.msg("압축이 들어 있지 않은 파일이에요")
    }
}

// "이름.part3.mp4" 모양이면 (이름, 3) 을 돌려준다
func splitPartInfo(_ url: URL) -> (base: String, index: Int)? {
    let f = url.lastPathComponent
    guard f.lowercased().hasSuffix(".mp4") else { return nil }
    let stem = String(f.dropLast(4))
    guard let r = stem.range(of: ".part", options: [.backwards, .caseInsensitive]) else { return nil }
    let num = stem[r.upperBound...]
    guard !num.isEmpty, num.allSatisfy({ $0.isNumber }), let idx = Int(num) else { return nil }
    return (String(stem[..<r.lowerBound]), idx)
}

// 같은 폴더에서 같은 이름의 조각 전부를 번호순으로 모은다
func siblingParts(of url: URL) throws -> [URL] {
    guard let info = splitPartInfo(url) else { return [url] }
    let dir = url.deletingLastPathComponent()
    let all = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])
    let parts = all.compactMap { u -> (URL, Int)? in
        guard let i = splitPartInfo(u), i.base == info.base else { return nil }
        return (u, i.index)
    }.sorted { $0.1 < $1.1 }
    return parts.map { $0.0 }
}

// 분할된 mp4 조각들을 하나의 zip으로 이어 붙인 뒤 풀기
func unzipSplit(_ parts: [URL], into outDir: URL, progress: ((Double) -> Void)? = nil) throws {
    let fm = FileManager.default
    let idxs = parts.compactMap { splitPartInfo($0)?.index }
    guard !idxs.isEmpty, idxs == Array(1...idxs.count) else {
        throw PackError.msg("분할 조각이 빠져 있어요 (part1부터 순서대로 모두 필요)")
    }
    try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

    // 앞쪽 더미 mp4 길이 = 첫 조각에서 처음 나오는 zip 시작 표시(PK\3\4)의 위치
    let h0 = try FileHandle(forReadingFrom: parts[0])
    let head = try h0.read(upToCount: 32 * 1024 * 1024) ?? Data()
    try h0.close()
    guard let r = head.range(of: Data([0x50, 0x4B, 0x03, 0x04])) else {
        throw PackError.msg("압축 시작 위치를 찾지 못했어요")
    }
    let skip = UInt64(r.lowerBound)

    let tmp = fm.temporaryDirectory.appendingPathComponent("thumbpack-join-" + UUID().uuidString + ".zip")
    fm.createFile(atPath: tmp.path, contents: nil)
    defer { try? fm.removeItem(at: tmp) }

    let outH = try FileHandle(forWritingTo: tmp)
    do {
        for (i, p) in parts.enumerated() {
            let inH = try FileHandle(forReadingFrom: p)
            try inH.seek(toOffset: skip)
            while true {
                guard let chunk = try inH.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { break }
                try outH.write(contentsOf: chunk)
            }
            try inH.close()
            progress?(0.5 * Double(i + 1) / Double(parts.count))
        }
        try outH.close()
    } catch {
        try? outH.close()
        throw error
    }

    do {
        try runTool("/usr/bin/unzip", ["-q", "-n", tmp.path, "-d", outDir.path], okStatuses: [0, 1])
    } catch {
        throw PackError.msg("조각을 합쳐 풀지 못했어요: \(error.localizedDescription)")
    }
    progress?(1.0)
}

// 끌어놓은 목록에서 같은 분할 묶음은 하나만 남긴다
func dedupeSplitParts(_ urls: [URL]) -> [URL] {
    var seen = Set<String>()
    var result: [URL] = []
    for u in urls {
        if let i = splitPartInfo(u) {
            let key = u.deletingLastPathComponent().path + "/" + i.base
            if seen.contains(key) { continue }
            seen.insert(key)
        }
        result.append(u)
    }
    return result
}

// 드롭된 항목 하나 처리: mp4 파일이면 그 파일, 폴더면 안의 mp4 전부. 풀어낸 mp4 개수를 돌려줍니다.
func unzipItem(_ item: URL, destDir: URL?, progress: ((Double) -> Void)? = nil) throws -> Int {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    fm.fileExists(atPath: item.path, isDirectory: &isDir)

    if isDir.boolValue {
        let all = try fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil,
                                             options: [.skipsHiddenFiles])
        let mp4s = all.filter { $0.pathExtension.lowercased() == "mp4" }
        if mp4s.isEmpty { throw PackError.msg("폴더 안에 mp4가 없어요") }
        let outDir = destDir ?? item.appendingPathComponent("restored")

        // 분할 묶음(base별)과 일반 mp4를 나눈다
        var groups: [String: [URL]] = [:]
        var normals: [URL] = []
        for f in mp4s {
            if let i = splitPartInfo(f) { groups[i.base, default: []].append(f) } else { normals.append(f) }
        }
        let totalJobs = normals.count + groups.count
        var done = 0
        var count = 0
        for f in normals {
            if (try? unzipOne(f, into: outDir)) != nil { count += 1 }
            done += 1
            progress?(Double(done) / Double(totalJobs))
        }
        for (_, g) in groups {
            let sorted = g.sorted { (splitPartInfo($0)?.index ?? 0) < (splitPartInfo($1)?.index ?? 0) }
            if (try? unzipSplit(sorted, into: outDir)) != nil { count += 1 }
            done += 1
            progress?(Double(done) / Double(totalJobs))
        }
        if count == 0 { throw PackError.msg("압축이 들어 있는 mp4가 없어요") }
        return count
    } else {
        guard item.pathExtension.lowercased() == "mp4" else {
            throw PackError.msg("mp4 파일이 아니에요")
        }
        let outDir = destDir ?? item.deletingLastPathComponent().appendingPathComponent("restored")
        if splitPartInfo(item) != nil {
            try unzipSplit(try siblingParts(of: item), into: outDir, progress: progress)
        } else {
            try unzipOne(item, into: outDir)
        }
        return 1
    }
}

// MARK: - 업데이트 (GitHub Releases)
struct ReleaseInfo {
    let version: String
    let zipURL: URL
    let notes: String
}

enum Updater {
    static func currentVersion() -> String {
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func isNewer(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            return s.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".").map { Int($0.filter { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // 최신 릴리즈 정보. 릴리즈나 zip이 아직 없으면 nil.
    static func fetchLatest(_ done: @escaping (Result<ReleaseInfo?, Error>) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest") else {
            done(.failure(PackError.msg("주소 오류"))); return
        }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("ThumbPack", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err { done(.failure(err)); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { done(.success(nil)); return }
            guard code == 200, let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String else {
                done(.failure(PackError.msg("GitHub 응답 오류 (\(code))"))); return
            }
            let assets = obj["assets"] as? [[String: Any]] ?? []
            guard let a = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".zip") == true }),
                  let s = a["browser_download_url"] as? String, let zu = URL(string: s) else {
                done(.success(nil)); return
            }
            let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            done(.success(ReleaseInfo(version: ver, zipURL: zu, notes: obj["body"] as? String ?? "")))
        }.resume()
    }

    // 새 앱을 내려받아 준비하고, 앱이 꺼질 때 교체 + 다시 실행하는 작은 스크립트를 띄워 둔다.
    static func install(_ rel: ReleaseInfo, done: @escaping (Error?) -> Void) {
        let dst = Bundle.main.bundlePath
        guard dst.hasSuffix(".app") else {
            done(PackError.msg("앱으로 실행 중일 때만 업데이트할 수 있어요")); return
        }
        let dstParent = (dst as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: dstParent) else {
            done(PackError.msg("앱이 있는 폴더(\(dstParent))에 쓸 수 없어요")); return
        }
        var req = URLRequest(url: rel.zipURL)
        req.setValue("ThumbPack", forHTTPHeaderField: "User-Agent")
        URLSession.shared.downloadTask(with: req) { tmpURL, resp, err in
            if let err = err { done(err); return }
            guard let tmpURL = tmpURL, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                done(PackError.msg("내려받기 실패")); return
            }
            do {
                let fm = FileManager.default
                let work = fm.temporaryDirectory.appendingPathComponent("thumbpack-update-" + UUID().uuidString)
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent("u.zip")
                try fm.moveItem(at: tmpURL, to: zip)
                let ex = work.appendingPathComponent("x")
                try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, ex.path])
                let newApp = ex.appendingPathComponent("ThumbPack.app")
                guard fm.fileExists(atPath: newApp.path) else {
                    throw PackError.msg("받은 파일에 ThumbPack.app이 없어요")
                }
                let script = work.appendingPathComponent("swap.sh")
                let sh = "#!/bin/sh\n"
                    + "while kill -0 \"$1\" 2>/dev/null; do sleep 0.3; done\n"
                    + "rm -rf \"$3.old\"\n"
                    + "mv \"$3\" \"$3.old\" && mv \"$2\" \"$3\" && xattr -dr com.apple.quarantine \"$3\"\n"
                    + "rm -rf \"$3.old\"\n"
                    + "open \"$3\"\n"
                try sh.write(to: script, atomically: true, encoding: .utf8)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", "nohup /bin/sh \"$0\" \"$1\" \"$2\" \"$3\" >/dev/null 2>&1 &",
                               script.path, "\(ProcessInfo.processInfo.processIdentifier)", newApp.path, dst]
                try p.run()
                p.waitUntilExit()
                done(nil)
            } catch {
                done(error)
            }
        }.resume()
    }
}

// MARK: - 드롭 영역 뷰
class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var highlighted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        highlighted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        let opts: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: opts) as? [URL],
              !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
        let fill: NSColor = highlighted
            ? NSColor.systemBlue.withAlphaComponent(0.18)
            : NSColor.labelColor.withAlphaComponent(0.05)
        fill.setFill()
        path.fill()

        path.lineWidth = 2
        path.setLineDash([7, 5], count: 2, phase: 0)
        let stroke: NSColor = highlighted
            ? NSColor.systemBlue
            : NSColor.labelColor.withAlphaComponent(0.3)
        stroke.setStroke()
        path.stroke()
    }
}

// MARK: - 앱 델리게이트
enum Mode {
    case pack
    case unzip
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var bg: NSVisualEffectView!
    var segmented: NSSegmentedControl!
    var dropView: DropView!
    var iconView: NSImageView!
    var titleLabel: NSTextField!
    var subLabel: NSTextField!
    var statusLabel: NSTextField!

    // ZIP -> MP4 옵션
    var checkText: NSButton!
    var textField: NSTextField!
    // 앞/뒤 텍스트 추가 옵션
    var checkPrefix: NSButton!
    var prefixField: NSTextField!
    var checkSuffix: NSButton!
    var suffixField: NSTextField!
    // 진행바
    var progressBar: NSProgressIndicator!
    var percentLabel: NSTextField!
    var checkDest: NSButton!
    var destButton: NSButton!
    var destLabel: NSTextField!
    // UNZIP 옵션
    var checkUnzipDest: NSButton!
    var unzipButton: NSButton!
    var unzipLabel: NSTextField!

    // 분할 크기 / 업데이트 옵션
    var splitLabel: NSTextField!
    var splitPopup: NSPopUpButton!
    var versionLabel: NSTextField!
    var updateModePopup: NSPopUpButton!
    var updateButton: NSButton!
    var updateBusy = false
    let splitChoices: [Int] = [0, 1, 2, 4, 5, 8, 9, 10, 20]   // GB (0 = 분할 안 함)

    var mode: Mode = .pack
    var destDir = URL(fileURLWithPath: "/Users/gun/Syncthing/SyncPixelB")
    var unzipDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")

    // 작업 대기열(순서대로 하나씩 처리). 여러 번 끌어놔도 모두 쌓임
    let queue = DispatchQueue(label: "thumbpack.queue", qos: .userInitiated)
    var pendingItems = 0
    var doneItems = 0
    var okItems = 0
    var failList: [String] = []
    var lastMessage = ""
    // 진행률: (끝난 항목 수 + 지금 처리 중인 항목의 진행도) / 이번 묶음의 전체 항목 수
    var batchTotal = 0
    var currentFraction: Double = 0

    let W: CGFloat = 320
    let H: CGFloat = 574

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let rect = NSRect(x: 0, y: 0, width: W, height: H)
        window = NSWindow(contentRect: rect,
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "ThumbPack"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.level = .floating
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true

        bg = NSVisualEffectView(frame: rect)
        bg.material = .underWindowBackground
        bg.blendingMode = .behindWindow
        bg.state = .active
        window.contentView = bg

        segmented = NSSegmentedControl(labels: ["ZIP → MP4", "UNZIP"],
                                       trackingMode: .selectOne,
                                       target: self,
                                       action: #selector(modeChanged(_:)))
        segmented.selectedSegment = 0
        bg.addSubview(segmented)

        dropView = DropView(frame: NSRect(x: 20, y: 64, width: W - 40, height: 150))
        dropView.onDrop = { [weak self] urls in self?.handle(urls) }
        bg.addSubview(dropView)

        iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 60, height: 60))
        iconView.isEditable = false
        iconView.contentTintColor = NSColor.secondaryLabelColor
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)
        dropView.addSubview(iconView)

        titleLabel = NSTextField(labelWithString: "")
        titleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        dropView.addSubview(titleLabel)

        subLabel = NSTextField(wrappingLabelWithString: "")
        subLabel.font = NSFont.systemFont(ofSize: 12)
        subLabel.textColor = NSColor.secondaryLabelColor
        subLabel.alignment = .center
        dropView.addSubview(subLabel)

        checkText = NSButton(checkboxWithTitle: "특정 텍스트로 썸네일 만들기",
                             target: self, action: #selector(optionChanged(_:)))
        bg.addSubview(checkText)

        textField = NSTextField(frame: .zero)
        textField.placeholderString = "썸네일에 넣을 글 (줄바꿈: \\n)"
        textField.isEnabled = false
        bg.addSubview(textField)

        checkPrefix = NSButton(checkboxWithTitle: "앞에 텍스트 추가",
                               target: self, action: #selector(optionChanged(_:)))
        checkPrefix.state = .off
        bg.addSubview(checkPrefix)

        prefixField = NSTextField(frame: .zero)
        prefixField.placeholderString = "앞에 붙일 글 (줄바꿈: \\n)"
        bg.addSubview(prefixField)

        checkSuffix = NSButton(checkboxWithTitle: "뒤에 텍스트 추가",
                               target: self, action: #selector(optionChanged(_:)))
        checkSuffix.state = .off
        bg.addSubview(checkSuffix)

        suffixField = NSTextField(frame: .zero)
        suffixField.placeholderString = "뒤에 붙일 글 (줄바꿈: \\n)"
        bg.addSubview(suffixField)

        checkDest = NSButton(checkboxWithTitle: "특정 위치로 보내기",
                             target: self, action: #selector(optionChanged(_:)))
        bg.addSubview(checkDest)

        destButton = NSButton(title: "위치 지정…", target: self, action: #selector(chooseDest(_:)))
        destButton.bezelStyle = .rounded
        bg.addSubview(destButton)

        destLabel = NSTextField(labelWithString: "")
        destLabel.font = NSFont.systemFont(ofSize: 11)
        destLabel.textColor = NSColor.secondaryLabelColor
        destLabel.lineBreakMode = .byTruncatingMiddle
        bg.addSubview(destLabel)

        checkUnzipDest = NSButton(checkboxWithTitle: "특정 위치에 Unzip하기",
                                  target: self, action: #selector(optionChanged(_:)))
        bg.addSubview(checkUnzipDest)

        unzipButton = NSButton(title: "위치 지정…", target: self, action: #selector(chooseUnzipDest(_:)))
        unzipButton.bezelStyle = .rounded
        bg.addSubview(unzipButton)

        unzipLabel = NSTextField(labelWithString: "")
        unzipLabel.font = NSFont.systemFont(ofSize: 11)
        unzipLabel.textColor = NSColor.secondaryLabelColor
        unzipLabel.lineBreakMode = .byTruncatingMiddle
        bg.addSubview(unzipLabel)

        splitLabel = NSTextField(labelWithString: "분할 크기 (mp4 1개 최대)")
        splitLabel.font = NSFont.systemFont(ofSize: 13)
        bg.addSubview(splitLabel)

        splitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for g in splitChoices { splitPopup.addItem(withTitle: g == 0 ? "분할 안 함" : "\(g) GB") }
        let savedGB = UserDefaults.standard.object(forKey: "splitGB") as? Int ?? 8
        splitPopup.selectItem(at: splitChoices.firstIndex(of: savedGB) ?? splitChoices.firstIndex(of: 8)!)
        splitPopup.target = self
        splitPopup.action = #selector(splitChanged(_:))
        bg.addSubview(splitPopup)

        versionLabel = NSTextField(labelWithString: "v\(Updater.currentVersion())")
        versionLabel.font = NSFont.systemFont(ofSize: 11)
        versionLabel.textColor = NSColor.secondaryLabelColor
        bg.addSubview(versionLabel)

        updateModePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        updateModePopup.addItems(withTitles: ["수동 업데이트", "자동 업데이트"])
        let isAuto = UserDefaults.standard.string(forKey: "updateMode") == "auto"
        updateModePopup.selectItem(at: isAuto ? 1 : 0)
        updateModePopup.controlSize = .small
        updateModePopup.font = NSFont.systemFont(ofSize: 11)
        updateModePopup.target = self
        updateModePopup.action = #selector(updateModeChanged(_:))
        bg.addSubview(updateModePopup)

        updateButton = NSButton(title: "업데이트 확인", target: self, action: #selector(checkUpdateNow(_:)))
        updateButton.bezelStyle = .rounded
        updateButton.controlSize = .small
        updateButton.font = NSFont.systemFont(ofSize: 11)
        bg.addSubview(updateButton)

        progressBar = NSProgressIndicator(frame: .zero)
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.doubleValue = 0
        bg.addSubview(progressBar)

        percentLabel = NSTextField(labelWithString: "0%")
        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        percentLabel.textColor = NSColor.secondaryLabelColor
        percentLabel.alignment = .right
        bg.addSubview(percentLabel)

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = NSColor.secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.frame = NSRect(x: 20, y: 36, width: W - 40, height: 50)
        bg.addSubview(statusLabel)

        updateUI()

        // 자동 업데이트: 켤 때 한 번 확인
        if UserDefaults.standard.string(forKey: "updateMode") == "auto" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.runUpdateCheck(userInitiated: false) }
        }

        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit ThumbPack",
                                   action: #selector(NSApplication.terminate(_:)),
                                   keyEquivalent: "q"))
        appMenu.insertItem(NSMenuItem(title: "업데이트 확인…", action: #selector(checkUpdateNow(_:)), keyEquivalent: "u"), at: 0)
        appMenu.insertItem(NSMenuItem.separator(), at: 1)
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    // MARK: 동작
    @objc func modeChanged(_ sender: NSSegmentedControl) {
        mode = (sender.selectedSegment == 0) ? .pack : .unzip
        updateUI()
    }

    @objc func optionChanged(_ sender: Any?) {
        textField.isEnabled = (checkText.state == .on)
        relayout()   // 입력창을 먼저 보이게 한 뒤에 포커스를 줘야 함
        let btn = sender as? NSButton
        if textField.isEnabled && btn === checkText {
            window.makeFirstResponder(textField)
        } else if btn === checkPrefix && checkPrefix.state == .on {
            window.makeFirstResponder(prefixField)
        } else if btn === checkSuffix && checkSuffix.state == .on {
            window.makeFirstResponder(suffixField)
        }
    }

    @objc func splitChanged(_ sender: Any?) {
        UserDefaults.standard.set(splitChoices[splitPopup.indexOfSelectedItem], forKey: "splitGB")
    }

    @objc func updateModeChanged(_ sender: Any?) {
        UserDefaults.standard.set(updateModePopup.indexOfSelectedItem == 1 ? "auto" : "manual", forKey: "updateMode")
    }

    @objc func checkUpdateNow(_ sender: Any?) {
        runUpdateCheck(userInitiated: true)
    }

    func alert(_ title: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.runModal()
    }

    func confirm(_ title: String, _ msg: String, ok: String, cancel: String = "취소") -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = msg
        a.addButton(withTitle: ok)
        a.addButton(withTitle: cancel)
        return a.runModal() == .alertFirstButtonReturn
    }

    // 업데이트 확인. 수동이면 설치 전에 물어보고, 자동이면 바로 받아 둔다.
    func runUpdateCheck(userInitiated: Bool) {
        if updateBusy { return }
        updateBusy = true
        let auto = (UserDefaults.standard.string(forKey: "updateMode") == "auto")
        Updater.fetchLatest { result in
            DispatchQueue.main.async {
                switch result {
                case .failure(let e):
                    self.updateBusy = false
                    if userInitiated { self.alert("업데이트 확인 실패", e.localizedDescription) }
                case .success(let rel):
                    let cur = Updater.currentVersion()
                    guard let rel = rel, Updater.isNewer(rel.version, cur) else {
                        self.updateBusy = false
                        if userInitiated { self.alert("최신 버전이에요", "현재 v\(cur)") }
                        return
                    }
                    if !auto {
                        let notes = String(rel.notes.prefix(300))
                        let ok = self.confirm("새 버전 v\(rel.version)", "현재 v\(cur)\n지금 받아서 설치할까요?\n\n\(notes)", ok: "설치")
                        if !ok { self.updateBusy = false; return }
                    }
                    self.setStatus("업데이트 내려받는 중…")
                    Updater.install(rel) { err in
                        DispatchQueue.main.async {
                            self.updateBusy = false
                            if let err = err {
                                self.setStatus("")
                                self.alert("업데이트 실패", err.localizedDescription)
                                return
                            }
                            self.setStatus("v\(rel.version) 설치 준비 완료")
                            let busy = self.pendingItems > 0 ? "\n(작업 중인 항목이 있으면 중단돼요)" : ""
                            if self.confirm("업데이트 준비됨",
                                            "v\(rel.version)을 적용하려면 앱을 다시 시작해야 해요.\n'나중에'를 누르면 앱을 끌 때 적용돼요.\(busy)",
                                            ok: "지금 다시 시작", cancel: "나중에") {
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            }
        }
    }

    func pickFolder(start: URL, message: String, done: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = start
        panel.prompt = "선택"
        panel.message = message
        panel.beginSheetModal(for: window) { resp in
            if resp == .OK, let u = panel.url { done(u) }
        }
    }

    @objc func chooseDest(_ sender: Any?) {
        pickFolder(start: destDir, message: "mp4를 보낼 위치를 선택하세요") { [weak self] u in
            self?.destDir = u
            self?.relayout()
        }
    }

    @objc func chooseUnzipDest(_ sender: Any?) {
        pickFolder(start: unzipDir, message: "압축을 풀 위치를 선택하세요") { [weak self] u in
            self?.unzipDir = u
            self?.relayout()
        }
    }

    // 위에서부터 차례로 배치하고, 남는 공간을 드롭 영역이 차지함 (겹치지 않음)
    func relayout() {
        let isPack = (mode == .pack)
        let left: CGFloat = 20
        let fw = W - 40

        segmented.frame = NSRect(x: left, y: H - 64, width: fw, height: 28)
        var top = H - 64 - 14   // 다음 요소의 윗선

        func place(_ v: NSView, h: CGFloat, x: CGFloat = 20, w: CGFloat? = nil) {
            v.frame = NSRect(x: x, y: top - h, width: w ?? fw, height: h)
            top -= h
        }

        // 전부 숨기고 필요한 것만 보여줌
        let all: [NSView] = [checkText, textField, checkPrefix, prefixField, checkSuffix, suffixField,
                             splitLabel, splitPopup,
                             checkDest, destButton, destLabel,
                             checkUnzipDest, unzipButton, unzipLabel]
        for v in all { v.isHidden = true }

        if isPack {
            checkText.isHidden = false
            place(checkText, h: 20); top -= 6
            textField.isHidden = false
            place(textField, h: 24); top -= 12

            checkPrefix.isHidden = false
            place(checkPrefix, h: 20); top -= 6
            if checkPrefix.state == .on {
                prefixField.isHidden = false
                place(prefixField, h: 24); top -= 6
            }
            top -= 6

            checkSuffix.isHidden = false
            place(checkSuffix, h: 20); top -= 6
            if checkSuffix.state == .on {
                suffixField.isHidden = false
                place(suffixField, h: 24); top -= 6
            }
            top -= 6

            splitLabel.isHidden = false
            splitPopup.isHidden = false
            splitLabel.frame = NSRect(x: left, y: top - 22, width: 170, height: 18)
            splitPopup.frame = NSRect(x: W - 20 - 110, y: top - 26, width: 110, height: 26)
            top -= 30
            top -= 6

            checkDest.isHidden = false
            let rowTop = top
            checkDest.frame = NSRect(x: left, y: rowTop - 22, width: 170, height: 20)
            if checkDest.state == .on {
                destButton.isHidden = false
                destButton.frame = NSRect(x: W - 20 - 100, y: rowTop - 26, width: 100, height: 28)
            }
            top -= 28
            if checkDest.state == .on {
                destLabel.isHidden = false
                destLabel.stringValue = "→ " + destDir.path
                place(destLabel, h: 16)
            }
        } else {
            checkUnzipDest.isHidden = false
            let rowTop = top
            checkUnzipDest.frame = NSRect(x: left, y: rowTop - 22, width: 180, height: 20)
            if checkUnzipDest.state == .on {
                unzipButton.isHidden = false
                unzipButton.frame = NSRect(x: W - 20 - 100, y: rowTop - 26, width: 100, height: 28)
            }
            top -= 28
            if checkUnzipDest.state == .on {
                unzipLabel.isHidden = false
                unzipLabel.stringValue = "→ " + unzipDir.path
                place(unzipLabel, h: 16)
            }
        }

        top -= 12
        let dropBottom: CGFloat = 122
        dropView.frame = NSRect(x: left, y: dropBottom, width: fw, height: max(100, top - dropBottom))

        // 드롭 영역 안 내용 가운데 정렬
        let w = dropView.bounds.width
        let h = dropView.bounds.height
        let total: CGFloat = 130
        let base = (h - total) / 2
        subLabel.frame = NSRect(x: 14, y: base, width: w - 28, height: 36)
        titleLabel.frame = NSRect(x: 10, y: base + 40, width: w - 20, height: 22)
        iconView.frame = NSRect(x: (w - 60) / 2, y: base + 70, width: 60, height: 60)

        // 진행바 (항상 드롭 영역 아래, 상태 글씨 위)
        progressBar.frame = NSRect(x: left, y: 98, width: fw - 48, height: 14)
        percentLabel.frame = NSRect(x: W - 20 - 44, y: 96, width: 44, height: 16)

        // 맨 아래 줄: 버전 / 업데이트 방식 / 확인 버튼
        versionLabel.frame = NSRect(x: left, y: 10, width: 54, height: 16)
        updateModePopup.frame = NSRect(x: 76, y: 7, width: 124, height: 22)
        updateButton.frame = NSRect(x: 206, y: 7, width: 94, height: 22)
    }

    func updateUI() {
        switch mode {
        case .pack:
            iconView.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
            titleLabel.stringValue = "파일·폴더를 넣어주세요"
            subLabel.stringValue = "각각 압축해서 썸네일 mp4로 만들어요\n(설정한 크기 이상이면 여러 mp4로 분할)"
        case .unzip:
            iconView.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
            titleLabel.stringValue = "unzip할 것을 넣어주세요"
            subLabel.stringValue = "mp4 파일 또는 mp4가 든 폴더"
        }
        relayout()
        if pendingItems == 0 { statusLabel.stringValue = lastMessage }
    }

    func updateProgress() {
        let total = Double(max(batchTotal, 1))
        let p = min(100.0, (Double(doneItems) + currentFraction) / total * 100.0)
        progressBar.doubleValue = p
        percentLabel.stringValue = "\(Int(p))%"
    }

    func setStatus(_ s: String) {
        statusLabel.stringValue = s
    }

    func handle(_ dropped: [URL]) {
        // 드롭 직후 바로 반환(Finder가 기다리지 않도록), 실제 작업은 대기열에서
        let currentMode = mode
        // UNZIP: 분할 조각(.part1.mp4, .part2.mp4 …)을 여러 개 끌어놔도 한 묶음으로 처리
        let urls = (currentMode == .unzip) ? dedupeSplitParts(dropped) : dropped
        let typed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // 입력창에 \n 이라고 쓰면 줄바꿈으로 바꿔 줌
        let nl: (String) -> String = { $0.replacingOccurrences(of: "\\n", with: "\n") }
        let thumbText: String? = (checkText.state == .on && !typed.isEmpty) ? nl(typed) : nil
        let prefixRaw = prefixField.stringValue
        let suffixRaw = suffixField.stringValue
        let prefix = (checkPrefix.state == .on && !prefixRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? nl(prefixRaw) : ""
        let suffix = (checkSuffix.state == .on && !suffixRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? nl(suffixRaw) : ""
        let packDest: URL? = (checkDest.state == .on) ? destDir : nil
        let gb = splitChoices[splitPopup.indexOfSelectedItem]
        let maxPart: Int64? = gb > 0 ? Int64(gb) * 1_000_000_000 : nil
        let unzipDest: URL? = (checkUnzipDest.state == .on) ? unzipDir : nil

        DispatchQueue.main.async {
            if self.pendingItems == 0 {
                self.doneItems = 0
                self.okItems = 0
                self.failList = []
                self.batchTotal = 0
                self.currentFraction = 0
            }
            self.pendingItems += urls.count
            self.batchTotal += urls.count
            self.updateProgress()
            self.setStatus("대기열에 \(urls.count)개 추가 (남은 \(self.pendingItems)개)")

            for u in urls {
                self.queue.async {
                    let report: (Double) -> Void = { f in
                        DispatchQueue.main.async {
                            self.currentFraction = f
                            self.updateProgress()
                        }
                    }
                    var okCount = 0
                    var failure: String? = nil
                    autoreleasepool {
                        do {
                            switch currentMode {
                            case .pack:
                                try packItem(u, thumbText: thumbText, prefix: prefix, suffix: suffix,
                                             destDir: packDest, maxPart: maxPart, progress: report)
                                okCount = 1
                            case .unzip:
                                okCount = try unzipItem(u, destDir: unzipDest, progress: report)
                            }
                        } catch {
                            failure = "\(u.lastPathComponent): \(error.localizedDescription)"
                        }
                    }
                    DispatchQueue.main.async {
                        self.pendingItems -= 1
                        self.doneItems += 1
                        self.currentFraction = 0
                        self.okItems += okCount
                        self.updateProgress()
                        if let f = failure { self.failList.append(f) }
                        if self.pendingItems > 0 {
                            self.setStatus("처리 중 \(self.doneItems)/\(self.doneItems + self.pendingItems)  \(u.lastPathComponent)")
                        } else {
                            var msg: String
                            switch currentMode {
                            case .pack:
                                let place = packDest.map { "\($0.lastPathComponent) 폴더로 보냈어요" } ?? "원본 옆에 만들었어요"
                                msg = "완료 \(self.okItems)/\(self.doneItems) · \(place)"
                            case .unzip:
                                let place = unzipDest.map { "\($0.lastPathComponent) 폴더에 풀었어요" } ?? "restored 폴더에 풀었어요"
                                msg = "완료 \(self.okItems)개 · \(place)"
                            }
                            if !self.failList.isEmpty {
                                msg += "\n실패 \(self.failList.count)개: " + self.failList.prefix(3).joined(separator: " / ")
                            }
                            self.lastMessage = msg
                            self.setStatus(msg)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 실행
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
