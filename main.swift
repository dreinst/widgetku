// Usage Widget: maskot kecil melayang; klik maskot untuk ringkasan pemakaian Claude Code dan router lokal.
// Detail Mac dan VPS ada di ikon menu bar, di samping Control Center.
// Tidak punya tombol close dan menolak Quit; sembunyikan dengan Cmd+H atau Option+U.
import Cocoa
import SwiftUI
import Carbon
import CoreWLAN

let home = FileManager.default.homeDirectoryForCurrentUser.path
// Server VPS opsional, bisa lebih dari satu, diatur lewat:
//   defaults write com.dreinst.usage-widget vpsHosts -array "nama=user@host" "nama2=user@host2"
// Kunci lama vpsHost (satu server tanpa nama) tetap dibaca kalau vpsHosts kosong.
struct VPSHost { let name: String, host: String }
let vpsHosts: [VPSHost] = (UserDefaults.standard.stringArray(forKey: "vpsHosts") ?? [UserDefaults.standard.string(forKey: "vpsHost") ?? ""])
    .filter { !$0.isEmpty }
    .map { e in
        let p = e.split(separator: "=", maxSplits: 1).map(String.init)
        return p.count == 2 ? VPSHost(name: p[0], host: p[1]) : VPSHost(name: "VPS", host: e)
    }

// MARK: umum

@discardableResult
func sh(_ exe: String, _ args: [String]) -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

// Awal hari lokal dalam format ISO UTC, cukup dibandingkan sebagai string dengan timestamp router.
func startOfTodayUTC() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Calendar.current.startOfDay(for: Date()))
}

// resets_at berformat 2026-10-27T03:59:59.840044+00:00; pecahan detik dibuang supaya bisa diparse.
func isoDate(_ iso: String?) -> Date? {
    guard let iso else { return nil }
    return ISO8601DateFormatter().date(from: iso.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
}

let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
func dayKey(_ d: Date) -> String { dayFmt.string(from: d) }

// MARK: log Claude Code

struct Agg: Codable {
    var msgs = 0, inp = 0, out = 0, cw = 0, cr = 0
    var cIn = 0.0, cOut = 0.0, cW = 0.0, cR = 0.0
    var cost: Double { cIn + cOut + cW + cR }
    var hitRate: Double { let all = Double(inp + cw + cr); return all > 0 ? Double(cr) / all * 100 : 0 }
    mutating func add(_ o: Agg) {
        msgs += o.msgs; inp += o.inp; out += o.out; cw += o.cw; cr += o.cr
        cIn += o.cIn; cOut += o.cOut; cW += o.cW; cR += o.cR
    }
}

// Harga per juta token: input, output, cache tulis 5 menit, cache tulis 1 jam, cache baca.
// Sama dengan tabel resmi yang dipakai ekstensi Claude Code Usage (diverifikasi 2026-09-30).
func price(_ model: String) -> [Double] {
    let n = model.lowercased()
    if n.contains("fable") || n.contains("mythos") { return n.contains("5-1") ? [10, 50, 12.5, 20, 0.25] : [10, 50, 12.5, 20, 1] }
    if n.contains("haiku") { return n.contains("3-5") ? [0.8, 4, 1, 1.6, 0.08] : [1, 5, 1.25, 2, 0.1] }
    if n.contains("opus") {
        if n.contains("opus-5-5") { return [4, 20, 5, 8, 0.2] }
        if n.range(of: #"opus-4-(1|2025)"#, options: .regularExpression) != nil { return [15, 75, 18.75, 30, 1.5] }
        return [5, 25, 6.25, 10, 0.5]
    }
    if n.contains("sonnet") { return n.contains("sonnet-5-5") ? [2, 10, 2.5, 4, 0.2] : [3, 15, 3.75, 6, 0.3] }
    return [0, 0, 0, 0, 0]
}

// Semua log dibaca sekali, hasilnya disimpan per hari per model. Berikutnya hanya baris baru yang diproses.
final class ClaudeLog {
    struct Cache: Codable {
        var offsets: [String: UInt64] = [:]
        var seen: [String: Int] = [:] // id respons -> output token yang sudah dihitung
        var days: [String: [String: Agg]] = [:]
    }
    let file = URL(fileURLWithPath: home + "/Library/Application Support/UsageWidget/claude.json")
    var c = Cache()
    let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    let needle = Data(#""usage""#.utf8)

    init() {
        if let d = try? Data(contentsOf: file), let x = try? JSONDecoder().decode(Cache.self, from: d) { c = x }
    }

    func scan() {
        var changed = false
        let root = URL(fileURLWithPath: home + "/.claude/projects")
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        for case let url as URL in en where url.pathExtension == "jsonl" { autoreleasepool {
            guard let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let size = rv.fileSize, let mod = rv.contentModificationDate else { return }
            let from = c.offsets[url.path] ?? 0
            guard UInt64(size) > from, let fh = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? fh.close() }
            try? fh.seek(toOffset: from)
            guard let data = try? fh.readToEnd(), let lastNL = data.lastIndex(of: 10) else { return }
            c.offsets[url.path] = from + UInt64(lastNL - data.startIndex + 1)
            changed = true
            for line in data[..<lastNL].split(separator: 10) where line.count > 200 && line.range(of: needle) != nil {
                guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let ts = j["timestamp"] as? String, let date = iso.date(from: ts),
                      let msg = j["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                      let id = msg["id"] as? String else { continue }
                let model = msg["model"] as? String ?? "?"
                guard model != "<synthetic>" else { continue }
                let n = { (k: String) in u[k] as? Int ?? 0 }
                let p = price(model)
                // Satu respons ditulis berulang selama streaming; output token baru lengkap di baris terakhir.
                if let prev = c.seen[id] {
                    let extra = n("output_tokens") - prev
                    if extra > 0 {
                        c.seen[id] = prev + extra
                        c.days[dayKey(date), default: [:]][model, default: Agg()].add(Agg(out: extra, cOut: Double(extra) * p[1] / 1e6))
                    }
                    continue
                }
                c.seen[id] = n("output_tokens")
                let cc = u["cache_creation"] as? [String: Any]
                let w1h = cc?["ephemeral_1h_input_tokens"] as? Int ?? 0
                let w5m = cc == nil ? n("cache_creation_input_tokens") : cc?["ephemeral_5m_input_tokens"] as? Int ?? 0
                var a = Agg(msgs: 1, inp: n("input_tokens"), out: n("output_tokens"), cw: n("cache_creation_input_tokens"), cr: n("cache_read_input_tokens"))
                a.cIn = Double(a.inp) * p[0] / 1e6
                a.cOut = Double(a.out) * p[1] / 1e6
                a.cW = (Double(w5m) * p[2] + Double(w1h) * p[3]) / 1e6
                a.cR = Double(a.cr) * p[4] / 1e6
                c.days[dayKey(date), default: [:]][model, default: Agg()].add(a)
            }
        } }
        if changed {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(c).write(to: file, options: .atomic)
        }
    }

    // Per model, diurutkan dari biaya terbesar, untuk hari ini / 30 hari / semua.
    func periods() -> [[(String, Agg)]] {
        let today = dayKey(Date())
        let from30 = dayKey(Calendar.current.date(byAdding: .day, value: -29, to: Date())!)
        let filters: [(String) -> Bool] = [{ $0 == today }, { $0 >= from30 }, { _ in true }]
        return filters.map { keep in
            var m: [String: Agg] = [:]
            for (d, models) in c.days where keep(d) { for (k, v) in models { m[k, default: Agg()].add(v) } }
            return m.sorted { $0.value.cost > $1.value.cost }
        }
    }
}

// MARK: data widget Claude

struct Snap {
    var periods: [[(String, Agg)]]?
    var quota: QuotaData?
    var r9: (req: Int, tok: Int)?, omni: (req: Int, tok: Int)?
    var at = Date()
}

struct QuotaData: Codable {
    var five: Double?, fiveAt: Date?, week: Double?, weekAt: Date?, at = Date()
}

// Mengembalikan data kuota, atau kode HTTP kalau gagal (429 = kena batas permintaan).
func fetchQuota() -> (QuotaData?, Int) {
    let cred = sh("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
    guard let cj = try? JSONSerialization.jsonObject(with: Data(cred.utf8)) as? [String: Any],
          let token = (cj["claudeAiOauth"] as? [String: Any])?["accessToken"] as? String else { return (nil, 0) }
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 10)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    let sem = DispatchSemaphore(value: 0)
    var body: Data?, code = 0
    URLSession.shared.dataTask(with: req) { d, r, _ in body = d; code = (r as? HTTPURLResponse)?.statusCode ?? 0; sem.signal() }.resume()
    sem.wait()
    guard code == 200, let b = body, let j = try? JSONSerialization.jsonObject(with: b) as? [String: Any] else { return (nil, code) }
    var q = QuotaData()
    if let f = j["five_hour"] as? [String: Any] { q.five = f["utilization"] as? Double; q.fiveAt = isoDate(f["resets_at"] as? String) }
    if let w = j["seven_day"] as? [String: Any] { q.week = w["utilization"] as? Double; q.weekAt = isoDate(w["resets_at"] as? String) }
    return (q, code)
}

func routerToday(_ db: String, _ table: String, _ tokExpr: String) -> (req: Int, tok: Int)? {
    let q = "select count(*), coalesce(sum(\(tokExpr)),0) from \(table) where timestamp >= '\(startOfTodayUTC())';"
    let out = sh("/usr/bin/sqlite3", ["-readonly", "-separator", " ", db, q]).split(separator: " ").compactMap { Int($0) }
    return out.count == 2 ? (out[0], out[1]) : nil
}

// Sesi Claude yang masih hidup, dibaca dari registri ~/.claude/sessions/<pid>.json. Berkas sesi yang
// prosesnya sudah mati dilewati. busy = sesi yang sedang mengerjakan sesuatu.
func liveSessions() -> (open: Int, busy: Int) {
    let dir = home + "/.claude/sessions"
    var open = 0, busy = 0
    for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
        guard let pid = Int32(f.dropLast(5)), kill(pid, 0) == 0,
              let d = FileManager.default.contents(atPath: dir + "/" + f),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
        open += 1
        if j["status"] as? String == "busy" { busy += 1 }
    }
    return (open, busy)
}

final class Store: ObservableObject {
    @Published var s: Snap?
    @Published var sessions = liveSessions()
    let log = ClaudeLog()
    var busy = false
    // Kuota diambil paling sering tiap 5 menit; kalau kena 429 tunggu 15 menit. Nilai terakhir disimpan
    // supaya tetap tampil setelah restart.
    var quota = (try? JSONDecoder().decode(QuotaData.self, from: UserDefaults.standard.data(forKey: "quota") ?? Data()))
    var nextQuota = Date.distantPast
    init() {
        refresh()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            let n = liveSessions()
            if let s = self, s.sessions != n { s.sessions = n }
        }
    }
    func refresh() {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .utility).async {
            var s = Snap()
            if Date() >= self.nextQuota {
                let (q, code) = fetchQuota()
                if let q {
                    self.quota = q
                    UserDefaults.standard.set(try? JSONEncoder().encode(q), forKey: "quota")
                    self.nextQuota = Date().addingTimeInterval(300)
                } else {
                    self.nextQuota = Date().addingTimeInterval(code == 429 ? 900 : 120)
                }
            }
            s.quota = self.quota
            s.r9 = routerToday(home + "/.9router/db/data.sqlite", "usageHistory", "promptTokens+completionTokens")
            s.omni = routerToday(home + "/.omniroute/storage.sqlite", "usage_history", "tokens_input+tokens_output")
            let first = s
            DispatchQueue.main.async { if self.s?.periods == nil { self.s = first; fitWindowSoon() } } // kuota tampil dulu, riwayat menyusul
            self.log.scan()
            s.periods = self.log.periods()
            let done = s
            DispatchQueue.main.async { self.s = done; self.busy = false; fitWindowSoon() }
        }
    }
}

// MARK: data Mac dan VPS

var prevTicks: [UInt32]?

func cpuPercent() -> Double {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
    }
    let t = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3] // user, system, idle, nice
    defer { prevTicks = t }
    guard let p = prevTicks else { return 0 }
    let d = zip(t, p).map { Double($0 &- $1) }
    let total = d.reduce(0, +)
    return total > 0 ? (total - d[2]) / total * 100 : 0
}

func ramUsed() -> Double {
    var vm = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    // Sama dengan "Memory Used" di Activity Monitor: app + wired + compressed.
    let pages = Double(vm.internal_page_count) - Double(vm.purgeable_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
    return pages * Double(vm_kernel_page_size)
}

// Tekanan memori versi macOS: 1 normal, 2 waspada, 4 kritis. Lebih jujur dari persen RAM terpakai.
func ramPressure() -> Int {
    var v: Int32 = 0, n = MemoryLayout<Int32>.size
    return sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0) == 0 ? Int(v) : 1
}
func pressureColor(_ l: Int) -> Color { levelColor(l >= 4 ? 100 : l >= 2 ? 75 : 0) }
func pressureName(_ l: Int) -> String { l >= 4 ? "Critical" : l >= 2 ? "Warning" : "Normal" }

// Total byte masuk dan keluar di semua antarmuka en* (Wi-Fi dan Ethernet).
func netBytes() -> (UInt64, UInt64) {
    var ifa: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifa) == 0 else { return (0, 0) }
    defer { freeifaddrs(ifa) }
    var i: UInt64 = 0, o: UInt64 = 0
    var p = ifa
    while let c = p {
        if let addr = c.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
           String(cString: c.pointee.ifa_name).hasPrefix("en"),
           let d = c.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
            i += UInt64(d.pointee.ifi_ibytes); o += UInt64(d.pointee.ifi_obytes)
        }
        p = c.pointee.ifa_next
    }
    return (i, o)
}

struct VPS {
    var cpu = 0.0, load = 0.0, cores = 0, ramTotal = 0.0, ramAvail = 0.0
    var diskUsed = 0.0, diskTotal = 0.0, diskPct = 0.0, up = 0, all = 0
    var rx = 0.0, tx = 0.0, rxTotal = 0.0, txTotal = 0.0, uptime = 0.0, ping: Double?
}

// Satu panggilan SSH yang hanya membaca. CPU dan bandwidth diukur selama 1 detik.
let vpsScript = #"""
i=$(ip route | awk '/default/{print $5;exit}'); s=/sys/class/net/$i/statistics
c1=$(head -1 /proc/stat); r1=$(cat $s/rx_bytes); t1=$(cat $s/tx_bytes); sleep 1
c2=$(head -1 /proc/stat); r2=$(cat $s/rx_bytes); t2=$(cat $s/tx_bytes)
cpu=$(echo "$c1 $c2" | awk '{a=0;b=0;for(k=2;k<=9;k++)a+=$k;for(k=13;k<=20;k++)b+=$k;print 100*(1-(($16+$17)-($5+$6))/(b-a))}')
read l _ < /proc/loadavg
echo $cpu $l $(nproc) $(free -m | awk '/Mem/{print $2, $7}') $(df -BG -P / | awk 'NR==2{print $3+0, $2+0, $5+0}') $(docker ps -q | wc -l) $(docker ps -aq | wc -l) $((r2-r1)) $((t2-t1)) $r2 $t2 $(cut -d. -f1 /proc/uptime)
"""#

func fetchVPS(_ vpsHost: String) -> VPS? {
    let v = sh("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", vpsHost, vpsScript]).split(separator: " ").compactMap { Double($0) }
    guard v.count == 15 else { return nil }
    var x = VPS(cpu: v[0], load: v[1], cores: Int(v[2]), ramTotal: v[3], ramAvail: v[4], diskUsed: v[5], diskTotal: v[6], diskPct: v[7],
                up: Int(v[8]), all: Int(v[9]), rx: v[10], tx: v[11], rxTotal: v[12], txTotal: v[13], uptime: v[14])
    let ping = sh("/sbin/ping", ["-c", "3", "-q", "-t", "5", String(vpsHost.split(separator: "@").last ?? "")])
    if let r = ping.range(of: #"= [\d.]+/([\d.]+)/"#, options: .regularExpression) {
        x.ping = Double(ping[r].split(separator: "/")[1])
    }
    return x
}

// Dijalankan hanya saat panel menu bar terbuka: data Mac tiap 2 detik, VPS tiap 30 detik.
final class Sys: ObservableObject {
    @Published var cpu = 0.0
    @Published var ramUsedGB = 0.0
    @Published var ramTotalGB = 0.0
    @Published var pressure = 1
    @Published var diskUsed = 0.0
    @Published var diskTotal = 0.0
    @Published var batt = ""
    @Published var down = 0.0
    @Published var up = 0.0
    @Published var wifiRate = 0.0
    @Published var rssi = 0
    @Published var noise = 0
    @Published var channel = 0
    // Data tiap VPS disimpan per alamat host.
    @Published var vps: [String: VPS] = [:]
    @Published var vpsAt: [String: Date] = [:]
    @Published var vpsLoading: Set<String> = []
    @Published var speed: (dl: Double, ul: Double, rpm: Int, at: Date)?
    @Published var testing = false
    var timer: Timer?, lastNet: (UInt64, UInt64, Date)?, ticks = 0

    func start() {
        ticks = 0
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    }
    func stop() { timer?.invalidate(); timer = nil; lastNet = nil }

    func tick() {
        cpu = cpuPercent()
        ramUsedGB = ramUsed() / 1e9
        ramTotalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1e9
        pressure = ramPressure()
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let t = v.volumeTotalCapacity, let a = v.volumeAvailableCapacityForImportantUsage {
            diskUsed = Double(Int64(t) - a) / 1e9; diskTotal = Double(t) / 1e9
        }
        let b = sh("/usr/bin/pmset", ["-g", "batt"])
        if let r = b.range(of: #"\d+%"#, options: .regularExpression) { batt = String(b[r]) + (b.contains("AC Power") ? ", charging" : "") }

        let (i, o) = netBytes(), now = Date()
        if let l = lastNet, i >= l.0, o >= l.1 {
            let dt = now.timeIntervalSince(l.2)
            down = Double(i - l.0) / dt; up = Double(o - l.1) / dt
        }
        lastNet = (i, o, now)
        if let w = CWWiFiClient.shared().interface() {
            wifiRate = w.transmitRate(); rssi = w.rssiValue(); noise = w.noiseMeasurement(); channel = w.wlanChannel()?.channelNumber ?? 0
        }

        // Semua VPS diambil bersamaan, masing-masing di antrean sendiri.
        if ticks % 15 == 0 {
            for h in vpsHosts.map(\.host) where !vpsLoading.contains(h) {
                vpsLoading.insert(h)
                DispatchQueue.global(qos: .utility).async {
                    let v = fetchVPS(h)
                    DispatchQueue.main.async { self.vps[h] = v; self.vpsAt[h] = Date(); self.vpsLoading.remove(h) }
                }
            }
        }
        ticks += 1
    }

    // Tes kecepatan internet bawaan macOS, sekitar 20 detik.
    func speedTest() {
        guard !testing else { return }
        testing = true
        DispatchQueue.global(qos: .utility).async {
            let out = sh("/usr/bin/networkQuality", ["-c"])
            let j = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
            DispatchQueue.main.async {
                if let j, let dl = j["dl_throughput"] as? Double, let ul = j["ul_throughput"] as? Double {
                    self.speed = (dl / 1e6, ul / 1e6, Int(j["responsiveness"] as? Double ?? 0), Date())
                }
                self.testing = false
            }
        }
    }
}

// MARK: aksi

func openClaude() {
    let path = home + "/Library/Application Support/UsageWidget/claude.command"
    try? "#!/bin/zsh -l\ncd ~\nexec \(home)/.local/bin/claude --dangerously-skip-permissions\n".write(toFile: path, atomically: true, encoding: .utf8)
    chmod(path, 0o755)
    sh("/usr/bin/open", ["-a", "Terminal", path])
}

// MARK: tampilan

let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
let track = Color(red: 0.27, green: 0.21, blue: 0.31)
let green = Color(red: 0.55, green: 0.8, blue: 0.4)
let mono = { (size: CGFloat, w: Font.Weight) in Font.system(size: size, weight: w, design: .monospaced) }

func fmtTok(_ n: Int) -> String {
    let d = Double(n)
    return n >= 1_000_000_000 ? (String(format: "%.1fB", d / 1e9)) : n >= 1_000_000 ? (String(format: "%.1fM", d / 1e6))
        : n >= 10_000 ? "\(n / 1000)K" : "\(n)"
}
let usdFmt: NumberFormatter = { let f = NumberFormatter(); f.locale = Locale(identifier: "en_US"); f.numberStyle = .decimal; return f }()
func fmtUSD(_ d: Double) -> String {
    usdFmt.maximumFractionDigits = d >= 1000 ? 0 : 2
    usdFmt.minimumFractionDigits = usdFmt.maximumFractionDigits
    return "$" + (usdFmt.string(from: NSNumber(value: d)) ?? "")
}
func fmtRate(_ bps: Double) -> String {
    bps >= 1e9 ? (String(format: "%.2f GB/s", bps / 1e9)) : bps >= 1e6 ? (String(format: bps < 1e7 ? "%.2f MB/s" : "%.1f MB/s", bps / 1e6)) : (String(format: "%.0f KB/s", bps / 1e3))
}
func fmtGB(_ b: Double) -> String { b >= 1e12 ? (String(format: "%.2f TB", b / 1e12)) : (String(format: "%.1f GB", b / 1e9)) }
func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }
func levelColor(_ p: Double) -> Color {
    p >= 90 ? Color(red: 0.9, green: 0.3, blue: 0.3) : p >= 70 ? orange : Color(red: 0.78, green: 0.85, blue: 0.35)
}
func modelName(_ m: String) -> String {
    // claude-opus-5-5 -> Opus 5.5
    let parts = m.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
    guard let first = parts.first else { return m }
    return first.capitalized + " " + parts.dropFirst().prefix(2).filter { $0.count <= 2 }.joined(separator: ".")
}
func countdown(_ d: Date?) -> String {
    guard let d else { return "" }
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    return m >= 1440 ? "\(m / 1440)d \(m % 1440 / 60)h" : m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

// Maskot pixel buatan sendiri. Matanya berkedip sesekali, kakinya bergoyang saat ada sesi Claude aktif.
struct Mascot: View {
    var size: CGFloat
    var busy = false
    static let body = [
        "..#######..",
        "..#######..",
        "##.#####.##",
        "##.#####.##",
        "..#######..",
        "..#######..",
    ]
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { t in
            let tick = Int(t.date.timeIntervalSinceReferenceDate * 4)
            let blink = tick % 24 == 0
            Canvas { ctx, sz in
                let c = sz.width / 11
                for (y, row) in Mascot.body.enumerated() {
                    for (x, ch) in row.enumerated() {
                        let isEye = ch == "." && (y == 2 || y == 3) && (x == 2 || x == 8)
                        guard ch == "#" || isEye else { continue }
                        let col: Color = isEye ? (blink && y == 2 ? orange : .black) : orange
                        ctx.fill(Path(CGRect(x: CGFloat(x) * c, y: CGFloat(y) * c, width: c + 0.5, height: c + 0.5)), with: .color(col))
                    }
                }
                let step = busy && tick % 2 == 1
                for x in (step ? [3, 5, 7] : [2, 4, 6, 8]) {
                    ctx.fill(Path(CGRect(x: CGFloat(x) * c, y: 6 * c, width: c + 0.5, height: c * 2)), with: .color(orange))
                }
            }
            .frame(width: size, height: size * 8 / 11)
        }
    }
}

// Maskot melompat dengan gaya peras-regang tiap kali kartunya muncul.
struct Hop { var y: CGFloat = 0; var sx: CGFloat = 1; var sy: CGFloat = 1 }
struct HopMascot: View {
    var size: CGFloat
    var busy = false
    @State var go = false
    var body: some View {
        Mascot(size: size, busy: busy)
            .keyframeAnimator(initialValue: Hop(), trigger: go) { v, h in
                v.scaleEffect(x: h.sx, y: h.sy, anchor: .bottom).offset(y: h.y)
            } keyframes: { _ in
                KeyframeTrack(\.y) {
                    CubicKeyframe(0, duration: 0.08)
                    SpringKeyframe(-size * 0.35, duration: 0.18)
                    SpringKeyframe(0, duration: 0.22)
                    SpringKeyframe(-size * 0.1, duration: 0.12)
                    SpringKeyframe(0, duration: 0.14)
                }
                KeyframeTrack(\.sx) {
                    CubicKeyframe(1.2, duration: 0.08)
                    CubicKeyframe(0.85, duration: 0.18)
                    CubicKeyframe(1.15, duration: 0.22)
                    SpringKeyframe(1, duration: 0.3)
                }
                KeyframeTrack(\.sy) {
                    CubicKeyframe(0.8, duration: 0.08)
                    CubicKeyframe(1.2, duration: 0.18)
                    CubicKeyframe(0.85, duration: 0.22)
                    SpringKeyframe(1, duration: 0.3)
                }
            }
            .onAppear { go.toggle() }
    }
}

struct Pill: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(track))
    }
}

struct Bar: View {
    let value: Double
    var height: CGFloat = 8
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(levelColor(value)).frame(width: max(height, g.size.width * min(value, 100) / 100))
            }
        }
        .frame(height: height)
    }
}

// Bar kotak-kotak, dipakai untuk CPU, RAM, dan disk.
struct Cells: View {
    let value: Double
    var color: Color?
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<16, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Double(i) < value / 100 * 16 ? color ?? levelColor(value) : track)
                    .frame(height: 9)
            }
        }
    }
}

struct Quota: View {
    let label: String, value: Double?, reset: Date?, at: Date?
    var body: some View {
        let passed = (reset ?? .distantFuture) < Date()
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(passed ? "0%" : value.map(pct) ?? "?").font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                Spacer()
                Pill(text: label)
            }
            Bar(value: passed ? 0 : value ?? 0)
            Text(at == nil ? "Quota not loaded yet, retrying shortly" : passed ? "Reset done, waiting for new data"
                 : "Resets in \(countdown(reset))" + (Date().timeIntervalSince(at!) > 600 ? " · data \(at!.formatted(.dateTime.hour().minute()))" : ""))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.75))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
    }
}

struct Line: View {
    let label: String, value: String
    var body: some View {
        HStack { Text(label).foregroundStyle(.white.opacity(0.6)); Spacer(); Text(value) }.font(mono(11, .regular)).monospacedDigit()
    }
}

struct Meter: View {
    let label: String, value: Double
    var color: Color?
    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.white.opacity(0.6)).frame(width: 34, alignment: .leading)
            Cells(value: value, color: color)
            Text(pct(value)).frame(width: 36, alignment: .trailing)
        }
        .font(mono(11, .regular)).monospacedDigit()
    }
}

struct Section<C: View>: View {
    let icon: String, title: String
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon).font(mono(10, .bold)).foregroundStyle(.white.opacity(0.5))
            content
        }
    }
}

struct Tile: View {
    let label: String, value: String
    var color: Color = .white
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(color).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
    }
}

let compColors = [Color(red: 0.35, green: 0.55, blue: 0.95), Color(red: 0.8, green: 0.65, blue: 0.2), Color(red: 0.65, green: 0.45, blue: 0.85), green]
let compNames = ["Input", "Output", "Cache write", "Cache read"]

// Komposisi biaya: input, output, cache tulis, cache baca.
struct Composition: View {
    let a: Agg
    var body: some View {
        let parts = [a.cIn, a.cOut, a.cW, a.cR], total = max(a.cost, 0.0001)
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { i in compColors[i].frame(width: g.size.width * parts[i] / total) }
                }
                .clipShape(Capsule())
            }
            .frame(height: 7)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    HStack(spacing: 4) {
                        Circle().fill(compColors[i]).frame(width: 6, height: 6)
                        Text("\(compNames[i]) \(fmtUSD(parts[i])) (\(Int(parts[i] / total * 100))%)").font(mono(9, .regular)).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
    }
}

struct ClaudeStats: View {
    let periods: [[(String, Agg)]]
    @AppStorage("period") var period = 0
    @AppStorage("openModel") var openModel = ""

    var body: some View {
        let models = periods[period]
        let t = models.reduce(into: Agg()) { $0.add($1.1) }
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $period) {
                Text("Today").tag(0); Text("30 days").tag(1); Text("All").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: period) { fitWindowSoon() }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                Tile(label: "Cost", value: fmtUSD(t.cost), color: green)
                Tile(label: "Responses", value: fmtTok(t.msgs))
                Tile(label: "Input", value: fmtTok(t.inp))
                Tile(label: "Output", value: fmtTok(t.out))
                Tile(label: "Cache write (miss)", value: fmtTok(t.cw))
                Tile(label: "Cache read (hit)", value: fmtTok(t.cr))
            }
            Line(label: "Cache hit rate", value: pct(t.hitRate))
            if t.msgs > 0 { Line(label: "Cost per response", value: fmtUSD(t.cost / Double(t.msgs))) }
            Composition(a: t)

            Text("PER MODEL").font(mono(10, .bold)).foregroundStyle(.white.opacity(0.5)).padding(.top, 2)
            ForEach(models.prefix(6), id: \.0) { m in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Image(systemName: openModel == m.0 ? "chevron.down" : "chevron.right").font(.system(size: 8))
                        Text(modelName(m.0)).foregroundStyle(Color(red: 0.75, green: 0.6, blue: 0.95))
                        Spacer()
                        Text(fmtUSD(m.1.cost)).foregroundStyle(green)
                    }
                    .font(mono(11, .semibold))
                    .contentShape(Rectangle())
                    .onTapGesture { openModel = openModel == m.0 ? "" : m.0; fitWindowSoon() }
                    if openModel == m.0 {
                        let p = price(m.0).map { (String(format: "%g", $0)) }
                        Group {
                            Line(label: "Input", value: fmtTok(m.1.inp))
                            Line(label: "Output", value: fmtTok(m.1.out))
                            Line(label: "Cache write", value: fmtTok(m.1.cw))
                            Line(label: "Cache read", value: fmtTok(m.1.cr))
                            Line(label: "Hit rate", value: pct(m.1.hitRate))
                            Line(label: "Responses", value: fmtTok(m.1.msgs))
                            Text("Price per 1M tokens: input $\(p[0]), output $\(p[1]), cache write $\(p[2]), cache read $\(p[4])")
                                .font(mono(9, .regular)).foregroundStyle(.white.opacity(0.45))
                        }
                        .padding(.leading, 12)
                    }
                }
            }
        }
    }
}

// Kartu keluar dari maskot: kecil, agak miring, lalu memantul ke ukuran penuh.
struct Tilt: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content.scaleEffect(on ? 0.15 : 1, anchor: .topTrailing).rotationEffect(.degrees(on ? -8 : 0), anchor: .topTrailing)
    }
}

struct Widget: View {
    @ObservedObject var store: Store
    @AppStorage("expanded") var expanded = false

    var body: some View {
        // Kartu membesar dan mengecil dari sudut kanan atas dengan pegas, seperti panel bawaan macOS.
        ZStack(alignment: .topTrailing) {
            if expanded { card(full, radius: 22).transition(pop) } else { card(mini, radius: 16).transition(pop) }
        }
        .foregroundStyle(.white)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0; fitWindowSoon() }
        .animation(.spring(response: 0.5, dampingFraction: 0.62), value: expanded)
        .padding(pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onChange(of: expanded) { if Date() >= animatingUntil { beginTransition(expand: expanded) } }
    }

    var pop: AnyTransition {
        .modifier(active: Tilt(on: true), identity: Tilt(on: false)).combined(with: .opacity)
    }

    // Bayangan digambar SwiftUI supaya ikut bergerak; bayangan jendela macOS tertinggal dari animasi.
    func card(_ v: some View, radius: CGFloat) -> some View {
        v.background(
            RoundedRectangle(cornerRadius: radius)
                .fill(LinearGradient(colors: [Color(white: 0.17), Color(red: 0.11, green: 0.08, blue: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: radius).stroke(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        )
    }

    // Jendela dibesarkan dulu baru kartu dianimasikan, supaya frame pertama tidak terpotong.
    func toggle() {
        beginTransition(expand: !expanded)
        if expanded { expanded = false } else { DispatchQueue.main.async { expanded = true } }
    }

    var mini: some View {
        HStack(spacing: 8) {
            HopMascot(size: 30, busy: store.sessions.busy > 0)
            VStack(alignment: .leading, spacing: 1) {
                // Paket tanpa batas 5 jam (misalnya Ultra): angka besar memakai kuota mingguan.
                if let q = store.s?.quota, q.five == nil {
                    Text(q.week.map(pct) ?? "…").font(mono(13, .bold)).foregroundStyle(levelColor(q.week ?? 0))
                    Text("weekly").font(mono(9, .medium)).foregroundStyle(.white.opacity(0.6))
                } else {
                    Text(store.s?.quota?.five.map(pct) ?? "…").font(mono(13, .bold)).foregroundStyle(levelColor(store.s?.quota?.five ?? 0))
                    Text(store.s?.quota?.week.map { pct($0) + " wk" } ?? "").font(mono(9, .medium)).foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .help("Click to see the summary")
    }

    var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HopMascot(size: 34, busy: store.sessions.busy > 0).onTapGesture(perform: toggle).help("Minimize")
                Text("Usage").font(.system(size: 22, weight: .bold, design: .serif))
                Spacer()
                Button(action: openClaude) {
                    Label("claude", systemImage: "terminal").font(mono(11, .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(orange.opacity(0.85)))
                }
                .buttonStyle(.plain).help("Open Claude in Terminal")
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Refresh now")
            }

            if let s = store.s {
                // Baris 5 jam disembunyikan kalau API tidak mengirim five_hour (paket Ultra).
                if s.quota == nil || s.quota?.five != nil {
                    Quota(label: "5-hour session", value: s.quota?.five, reset: s.quota?.fiveAt, at: s.quota?.at)
                }
                Quota(label: "Weekly", value: s.quota?.week, reset: s.quota?.weekAt, at: s.quota?.at)

                let n = store.sessions
                Text(n.busy > 0 ? "✻ Working… \(n.busy) of \(n.open) sessions" : n.open > 0 ? "✻ Idle, \(n.open) sessions open" : "✻ Idle, no sessions")
                    .font(mono(12, .medium)).foregroundStyle(n.busy > 0 ? orange : .white.opacity(0.5))
                    .frame(maxWidth: .infinity)

                Divider().overlay(.white.opacity(0.1))

                if let p = s.periods {
                    ClaudeStats(periods: p)
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Counting Claude log history…").font(mono(11, .regular)) }
                }

                Section(icon: "arrow.triangle.branch", title: "LOCAL ROUTERS TODAY") {
                    Line(label: "9router", value: s.r9.map { "\($0.req) req · \(fmtTok($0.tok)) tok" } ?? "unavailable")
                    Line(label: "OmniRoute", value: s.omni.map { "\($0.req) req · \(fmtTok($0.tok)) tok" } ?? "unavailable")
                }
                Text("Updated \(s.at.formatted(.dateTime.hour().minute()))").font(mono(10, .regular))
                    .foregroundStyle(.white.opacity(0.4)).frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(width: 310)
    }
}

// Panel menu bar: detail Mac dan VPS.
struct SysPanel: View {
    @ObservedObject var sys: Sys

    // Isi lebih tinggi dari layar dibuat bisa digulir, supaya popover tidak naik menutupi menu bar.
    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { popoverHeight($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.1))
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Section(icon: "laptopcomputer", title: "MAC") {
                Meter(label: "CPU", value: sys.cpu)
                Meter(label: "RAM", value: sys.ramTotalGB > 0 ? sys.ramUsedGB / sys.ramTotalGB * 100 : 0, color: pressureColor(sys.pressure))
                Meter(label: "Disk", value: sys.diskTotal > 0 ? sys.diskUsed / sys.diskTotal * 100 : 0)
                Line(label: "RAM", value: (String(format: "%.1f of %.0f GB", sys.ramUsedGB, sys.ramTotalGB)))
                HStack { Text("Pressure").foregroundStyle(.white.opacity(0.6)); Spacer(); Text(pressureName(sys.pressure)).foregroundStyle(pressureColor(sys.pressure)) }
                    .font(mono(11, .regular))
                Line(label: "Disk", value: (String(format: "%.0f of %.0f GB", sys.diskUsed, sys.diskTotal)))
                if !sys.batt.isEmpty { Line(label: "Battery", value: sys.batt) }
            }
            Section(icon: "wifi", title: "MAC NETWORK") {
                Line(label: "↓ Download", value: fmtRate(sys.down))
                Line(label: "↑ Upload", value: fmtRate(sys.up))
                if sys.wifiRate > 0 {
                    Line(label: "Wi-Fi link", value: "\(Int(sys.wifiRate)) Mbps · channel \(sys.channel)")
                    Line(label: "Signal", value: "\(sys.rssi) dBm · \(sys.rssi >= -60 ? "strong" : sys.rssi >= -70 ? "fair" : "weak")")
                    Line(label: "Quality (SNR)", value: "\(sys.rssi - sys.noise) dB")
                }
                if let sp = sys.speed {
                    Line(label: "Internet ↓", value: (String(format: "%.1f Mbps (%.1f MB/s)", sp.dl, sp.dl / 8)))
                    Line(label: "Internet ↑", value: (String(format: "%.1f Mbps (%.1f MB/s)", sp.ul, sp.ul / 8)))
                    Line(label: "Responsiveness", value: "\(sp.rpm) RPM (tested \(sp.at.formatted(.dateTime.hour().minute())))")
                }
                Button(sys.testing ? "Testing speed… (~20 s)" : "Test internet speed") { sys.speedTest() }
                    .disabled(sys.testing).controlSize(.small)
            }
            ForEach(vpsHosts, id: \.host) { h in vpsSection(h) }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: 300)
    }

    // Satu bagian per VPS, judulnya memakai nama dari pengaturan vpsHosts.
    func vpsSection(_ h: VPSHost) -> some View {
        Section(icon: "server.rack", title: h.name == "VPS" ? "VPS" : "VPS " + h.name.uppercased()) {
            if let v = sys.vps[h.host] {
                Meter(label: "CPU", value: v.cpu)
                Meter(label: "RAM", value: (v.ramTotal - v.ramAvail) / v.ramTotal * 100)
                Meter(label: "Disk", value: v.diskPct)
                Line(label: "Load", value: (String(format: "%.2f · %d cores", v.load, v.cores)))
                Line(label: "RAM", value: (String(format: "%.1f of %.1f GB", (v.ramTotal - v.ramAvail) / 1024, v.ramTotal / 1024)))
                Line(label: "Disk", value: "\(Int(v.diskUsed)) of \(Int(v.diskTotal)) GB")
                Line(label: "↓ In", value: fmtRate(v.rx))
                Line(label: "↑ Out", value: fmtRate(v.tx))
                Line(label: "Total since boot", value: "↓ \(fmtGB(v.rxTotal)) · ↑ \(fmtGB(v.txTotal))")
                Line(label: "Ping from Mac", value: v.ping.map { (String(format: "%.0f ms", $0)) } ?? "unavailable")
                Line(label: "Container", value: "\(v.up) running of \(v.all)")
                Line(label: "Uptime", value: "\(Int(v.uptime) / 86400)d \(Int(v.uptime) % 86400 / 3600)h")
            } else if sys.vpsLoading.contains(h.host) {
                HStack { ProgressView().controlSize(.small); Text("Connecting to VPS…").font(mono(11, .regular)) }
            } else {
                Text("VPS unreachable").font(mono(11, .regular)).foregroundStyle(.white.opacity(0.5))
            }
            if let at = sys.vpsAt[h.host] {
                Text("VPS updated \(at.formatted(.dateTime.hour().minute().second()))").font(mono(9, .regular))
                    .foregroundStyle(.white.opacity(0.4)).frame(maxWidth: .infinity, alignment: .trailing)
                }
        }
    }
}

// MARK: aplikasi

let sys = Sys()

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var allowQuit = false
    func applicationDidFinishLaunching(_ n: Notification) {
        // Logout atau matikan Mac tetap boleh menutup app.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in self?.allowQuit = true }
    }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply { allowQuit ? .terminateNow : .terminateCancel }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWidget(); return true }
    func popoverWillShow(_ n: Notification) { sys.start() }
    func popoverDidClose(_ n: Notification) { sys.stop() }
    @objc func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown { popover.performClose(nil) } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

// Jendela tanpa bingkai tetap bisa menerima Cmd+H. Ditekan lalu digeser lebih dari 3 pt = pindah jendela,
// klik biasa tetap sampai ke tombol dan maskot.
final class Panel: NSWindow {
    override var canBecomeKey: Bool { true }
    var down: NSEvent?
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { down = e }
        if e.type == .leftMouseUp { down = nil }
        if e.type == .leftMouseDragged, let d = down, hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 3 {
            down = nil
            miniTopRight = nil
            performDrag(with: d)
            return
        }
        super.sendEvent(e)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

let window = Panel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
window.isOpaque = false
window.backgroundColor = .clear
window.hasShadow = false
window.isMovableByWindowBackground = true
window.level = .floating
window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
final class Host<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true } }
let host = Host(rootView: Widget(store: Store()))
host.sizingOptions = []
window.contentView = host
if !window.setFrameUsingName("UsageWidgetMini"), let scr = NSScreen.main?.visibleFrame {
    window.setFrameTopLeftPoint(NSPoint(x: scr.maxX - 140, y: scr.maxY - 20))
}
window.setFrameAutosaveName("UsageWidgetMini")

// Ikon menu bar. Item baru muncul paling dekat ke Control Center.
let popover = NSPopover()
popover.behavior = .transient
popover.appearance = NSAppearance(named: .darkAqua)
let popoverHost = NSHostingController(rootView: SysPanel(sys: sys))
popoverHost.sizingOptions = [] // tinggi diatur sendiri lewat popoverHeight, bukan oleh SwiftUI
popover.contentViewController = popoverHost
popover.contentSize = NSSize(width: 300, height: 600)
// Tinggi popover = tinggi isi, maksimal setinggi layar (sisanya digulir).
func popoverHeight(_ content: CGFloat) {
    let h = min(content, (NSScreen.main?.visibleFrame.height ?? 800) - 30)
    if abs(popover.contentSize.height - h) > 1 { popover.contentSize = NSSize(width: 300, height: h) }
}
popover.delegate = delegate
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
statusItem.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "Mac and VPS")
statusItem.button?.imagePosition = .imageLeading
statusItem.button?.target = delegate
statusItem.button?.action = #selector(AppDelegate.togglePopover(_:))
// RAM punya ikon sendiri di kiri kecepatan jaringan. Klik juga membuka panel yang sama.
let ramItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
ramItem.button?.image = NSImage(systemSymbolName: "memorychip", accessibilityDescription: "RAM")
ramItem.button?.imagePosition = .imageLeading
ramItem.button?.target = delegate
ramItem.button?.action = #selector(AppDelegate.togglePopover(_:))

// Jendela lebih besar dari kartu sebesar pad (transparan) supaya pantulan, miring, dan bayangan tidak terpotong.
let pad: CGFloat = 20
var animatingUntil = Date.distantPast
var cardSize = CGSize.zero
// Sudut kanan atas maskot sebelum ringkasan dibuka. Ringkasan bisa terdorong naik supaya muat di layar,
// jadi saat mengecil maskot dikembalikan ke sini, bukan ke sudut ringkasan.
var miniTopRight: NSPoint?
func beginTransition(expand: Bool) {
    animatingUntil = Date().addingTimeInterval(0.9)
    if expand, let vf = window.screen?.visibleFrame {
        if miniTopRight == nil { miniTopRight = NSPoint(x: window.frame.maxX, y: window.frame.maxY) }
        place(NSSize(width: 310 + pad * 2, height: min(900, vf.height)))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.95, execute: fitWindow)
}

// Kecepatan unduh dan unggah selalu tampil di menu bar, dua baris kecil di samping ikon. Satuan KB, MB, atau GB menyesuaikan besarnya.
var menuNet = netBytes(), menuNetAt = Date(), ramIconLevel = -1
func updateMenuSpeed() {
    let (i, o) = netBytes(), now = Date(), dt = now.timeIntervalSince(menuNetAt)
    let down = i >= menuNet.0 ? Double(i - menuNet.0) / dt : 0, up = o >= menuNet.1 ? Double(o - menuNet.1) / dt : 0
    menuNet = (i, o); menuNetAt = now
    let para = NSMutableParagraphStyle()
    para.alignment = .right
    para.maximumLineHeight = 10
    let t = NSAttributedString(string: "↑ \(fmtRate(up))\n↓ \(fmtRate(down))", attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium), .paragraphStyle: para, .baselineOffset: -5])
    statusItem.button?.attributedTitle = t

    // RAM: persen dan nama tekanan memori di atas, GB terpakai dari total di bawah.
    // Teks dan ikon chip diwarnai menurut tekanan memori: hijau Normal, oranye Warning, merah Critical.
    let used = ramUsed(), total = Double(ProcessInfo.processInfo.physicalMemory), lvl = ramPressure()
    let warna = NSColor(pressureColor(lvl))
    ramItem.button?.attributedTitle = NSAttributedString(
        string: "\(pct(used / total * 100)) \(pressureName(lvl))\n" + String(format: "%.1f/%.1f GB", used / 1e9, total / 1e9),
        attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium), .paragraphStyle: para,
                     .baselineOffset: -5, .foregroundColor: warna])
    if lvl != ramIconLevel {
        ramIconLevel = lvl
        ramItem.button?.image = NSImage(systemSymbolName: "memorychip", accessibilityDescription: "RAM")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [warna]))
    }
    ramItem.button?.toolTip = "RAM \(String(format: "%.1f of %.1f GB", used / 1e9, total / 1e9)), pressure \(pressureName(lvl))"
}
updateMenuSpeed()
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in updateMenuSpeed() }

// Ukuran jendela mengikuti isi, kecuali selama animasi. Sudut kanan atas tetap di tempat supaya ringkasan
// membuka ke kiri bawah, lalu digeser masuk kalau keluar layar.
func fitWindow() {
    if Date() < animatingUntil { return }
    let size = NSSize(width: cardSize.width + pad * 2, height: cardSize.height + pad * 2)
    if !UserDefaults.standard.bool(forKey: "expanded"), let p = miniTopRight {
        miniTopRight = nil
        place(size, topRight: p)
    } else {
        place(size)
    }
}
func place(_ size: NSSize, topRight: NSPoint? = nil) {
    guard size.width > 0, size.height > 0 else { return }
    let tr = topRight ?? NSPoint(x: window.frame.maxX, y: window.frame.maxY)
    var f = NSRect(x: tr.x - size.width, y: tr.y - size.height, width: size.width, height: size.height)
    if let scr = window.screen?.visibleFrame {
        f.origin.x = min(max(f.minX, scr.minX), scr.maxX - f.width)
        f.origin.y = min(max(f.minY, scr.minY), scr.maxY - f.height)
    }
    window.setFrame(f, display: true)
}
func fitWindowSoon() { DispatchQueue.main.async(execute: fitWindow) }

// Tampil dan sembunyi memudar, bukan hilang mendadak.
func showWidget() {
    window.alphaValue = 0
    app.unhide(nil)
    window.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { c in c.duration = 0.25; window.animator().alphaValue = 1 }
}
func hideWidget() {
    NSAnimationContext.runAnimationGroup({ c in c.duration = 0.2; window.animator().alphaValue = 0 }) {
        app.hide(nil)
        window.alphaValue = 1
    }
}
func toggleWidget() {
    if app.isHidden || !window.isVisible { showWidget() } else { hideWidget() }
}

// Cmd+H menyembunyikan; Cmd+Q dan Cmd+W ditelan.
NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
    guard e.modifierFlags.contains(.command) else { return e }
    switch e.charactersIgnoringModifiers {
    case "h": hideWidget(); return nil
    case "q", "w": return nil
    default: return e
    }
}

// Ringkasan mengecil sendiri kalau 15 detik tidak diklik, digulir, atau diketik.
var lastTouch = Date()
let touchLog = FileHandle(forWritingAtPath: { let p = NSHomeDirectory() + "/Library/Logs/UsageWidget.log"; FileManager.default.createFile(atPath: p, contents: nil); return p }())!
func logTouch(_ t: String) { touchLog.write("\(Date().formatted(.dateTime.hour().minute().second())) \(t)\n".data(using: .utf8)!) }
NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { e in
    lastTouch = Date()
    if UserDefaults.standard.bool(forKey: "expanded") { logTouch("sentuh \(e.type.rawValue) jendela \(e.window === window ? "widget" : String(describing: e.window))") }
    return e
}
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
    if UserDefaults.standard.bool(forKey: "expanded"), Date().timeIntervalSince(lastTouch) > 15 {
        logTouch("mengecil otomatis")
        beginTransition(expand: false)
        UserDefaults.standard.set(false, forKey: "expanded")
    }
}

// Shortcut global Option+U untuk tampil/sembunyi.
var hotKey: EventHotKeyRef?
var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in toggleWidget(); return noErr }, 1, &spec, nil, nil)
RegisterEventHotKey(UInt32(kVK_ANSI_U), UInt32(optionKey), EventHotKeyID(signature: 0x55534757, id: 1), GetApplicationEventTarget(), 0, &hotKey)

showWidget()
fitWindowSoon()
app.run()
