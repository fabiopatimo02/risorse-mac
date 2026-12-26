// Risorse Mac: nella barra una voce a scelta (CPU, GPU, RAM, scambio o SSD), nel menu tutte. Legge solo contatori del sistema.
import Cocoa
import IOKit
import IOKit.ps
import ServiceManagement

// MARK: - Letture

let pagina = Double(vm_kernel_page_size)
let ramTotale = Double(ProcessInfo.processInfo.physicalMemory)

func tacche() -> (attive: UInt32, tutte: UInt32) {
    var i = host_cpu_load_info(), n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(porta, HOST_CPU_LOAD_INFO, $0, &n) } }
    guard ok == KERN_SUCCESS else { return (0, 0) }
    let a = i.cpu_ticks.0 &+ i.cpu_ticks.1 &+ i.cpu_ticks.3; return (a, a &+ i.cpu_ticks.2)      // 2 = a riposo
}
let porta = mach_host_self()

/// RAM usata come la conta Monitoraggio Attività (app + di sistema + compressa), e pagine scambiate con l'SSD dall'accensione.
func memoria() -> (usata: Double, versoSSD: Double, versoRAM: Double) {
    var m = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &m) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(porta, HOST_VM_INFO64, $0, &n) } }
    guard ok == KERN_SUCCESS else { return (0, 0, 0) }
    let p = Double(m.internal_page_count) - Double(m.purgeable_count) + Double(m.wire_count) + Double(m.compressor_page_count)
    return (p * pagina, Double(m.swapouts) * pagina, Double(m.swapins) * pagina)
}
func scambioUsato() -> Double { var s = xsw_usage(), n = MemoryLayout<xsw_usage>.size; return sysctlbyname("vm.swapusage", &s, &n, nil, 0) == 0 ? Double(s.xsu_used) : 0 }

let schedaGrafica: io_service_t = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
func gpu() -> Double? {
    guard schedaGrafica != 0, let o = IORegistryEntryCreateCFProperty(schedaGrafica, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { return nil }
    return (o["Device Utilization %"] as? NSNumber).map { min(1, $0.doubleValue / 100) }
}

/// Il disco fisico su cui sta macOS: si risale dal volume al suo SSD.
let ssdInterno: io_service_t = {
    var s = statfs(); guard statfs("/System/Volumes/Data", &s) == 0 else { return 0 }
    let dev = withUnsafeBytes(of: s.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.replacingOccurrences(of: "/dev/", with: "")
    guard let m = IOBSDNameMatching(kIOMainPortDefault, 0, dev) else { return 0 }
    let v = IOServiceGetMatchingService(kIOMainPortDefault, m); guard v != 0 else { return 0 }
    defer { IOObjectRelease(v) }
    var it: io_iterator_t = 0
    guard IORegistryEntryCreateIterator(v, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents), &it) == KERN_SUCCESS else { return 0 }
    defer { IOObjectRelease(it) }
    while case let o = IOIteratorNext(it), o != 0 { if IOObjectConformsTo(o, "IOBlockStorageDriver") != 0 { return o }; IOObjectRelease(o) }
    return 0
}()
func passatiSSD() -> (letti: Double, scritti: Double)? {
    guard ssdInterno != 0, let o = IORegistryEntryCreateCFProperty(ssdInterno, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { return nil }
    func v(_ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
    return (v("Bytes (Read)"), v("Bytes (Write)"))
}
func spazio() -> (libero: Double, totale: Double) {
    var s = statfs(); guard statfs("/System/Volumes/Data", &s) == 0 else { return (0, 1) }
    return (Double(s.f_bavail) * Double(s.f_bsize), max(1, Double(s.f_blocks) * Double(s.f_bsize)))
}

/// Processore usato finora da ogni app (con i suoi processi di servizio). Si guarda solo a menu aperto.
var nomiProcessi: [Int32: String] = [:]
func usoPerApp() -> [String: Double] {
    var pid = [Int32](repeating: 0, count: 4096), base = mach_timebase_info_data_t(); mach_timebase_info(&base)
    let n = Int(proc_listallpids(&pid, Int32(pid.count * 4))); guard n > 0 else { return [:] }
    var usi: [String: Double] = [:], vivi: [Int32: String] = [:]
    for p in pid.prefix(n) where p > 0 {
        var t = proc_taskinfo(); let z = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(p, PROC_PIDTASKINFO, 0, &t, z) == z else { continue }
        let nome = nomiProcessi[p] ?? nomeApp(p); vivi[p] = nome
        usi[nome, default: 0] += Double(t.pti_total_user + t.pti_total_system) * Double(base.numer) / Double(base.denom) / 1e9
    }
    nomiProcessi = vivi; return usi
}
func nomeApp(_ p: Int32) -> String {
    var b = [CChar](repeating: 0, count: 4096); guard proc_pidpath(p, &b, 4096) > 0 else { return "macOS" }
    let via = String(cString: b)
    if via.contains("com.apple.WebKit") { return "Pagine web" }      // i processi di Safari e delle app che mostrano siti
    if let r = via.range(of: ".app/") { return ((String(via[..<r.lowerBound]) as NSString).lastPathComponent) }
    return (via as NSString).lastPathComponent
}

var aBatteriaLetto = (alle: -999.0, v: false)
var aBatteria: Bool {
    let t = ProcessInfo.processInfo.systemUptime
    if t - aBatteriaLetto.alle >= 10 {
        let s = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        aBatteriaLetto = (t, s.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? } == "Battery Power" || ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
    return aBatteriaLetto.v
}

// MARK: - Le cinque voci

enum Voce: String, CaseIterable {
    case cpu, gpu, ram, scambio, ssd
    var nome: String { switch self { case .cpu: return "CPU"; case .gpu: return "GPU"; case .ram: return "RAM"; case .scambio: return "Scambio RAM e SSD"; case .ssd: return "SSD" } }
    var simbolo: String { switch self { case .cpu: return "cpu"; case .gpu: return "cube"; case .ram: return "memorychip.fill"; case .scambio: return "arrow.left.arrow.right"; case .ssd: return "internaldrive" } }
}
enum Allerta { case no, occhio, grave
    var colore: NSColor? { self == .no ? nil : self == .occhio ? .systemOrange : .systemRed } }

func virgola(_ x: Double) -> String { String(format: "%.1f", x).replacingOccurrences(of: ".", with: ",") }
func gbRam(_ b: Double) -> String { virgola(b / 1_073_741_824) + " GB" }          // la memoria si conta in 1024, i dischi in 1000 (come fa macOS)
func gbDisco(_ b: Double) -> String { "\(Int((b / 1e9).rounded())) GB" }
func pct(_ f: Double) -> String { "\(Int((min(1, max(0, f)) * 100).rounded()))%" }
func veloce(_ b: Double) -> String { b >= 1e9 ? virgola(b / 1e9) + " GB/s" : b >= 1e6 ? "\(Int((b / 1e6).rounded())) MB/s" : "0 MB/s" }

/// Rosso solo se il valore resta alto per 8 secondi; torna normale quando scende sotto la soglia bassa. Così un picco non fa lampeggiare i numeri.
struct Sforzo {
    let su: Double, giu: Double; var dal: Double?, visto = -999.0, rosso = false
    mutating func segna(_ x: Double?, _ ora: Double) {
        guard let x else { return }
        if ora - visto > 15 { dal = nil; rosso = false }      // non lo guardavo: riparto da capo
        visto = ora
        if x >= su { if dal == nil { dal = ora }; if ora - dal! >= 8 { rosso = true } } else { dal = nil; if x < giu { rosso = false } }
    }
}

/// Quanto scalda: 0 normale, 1 caldo, 2 molto caldo. Per tornare indietro deve scendere di 3 gradi, così le ondine non lampeggiano.
func livelloCaldo(_ v: Voce, _ gradi: Float, prima: Int) -> Int {
    let s: (Float, Float) = v == .ssd ? (60, 70) : (85, 100)
    if gradi >= s.1 || (prima == 2 && gradi > s.1 - 3) { return 2 }
    return gradi >= s.0 || (prima >= 1 && gradi > s.0 - 3) ? 1 : 0
}

/// Il Mac sta frenando il chip? Lo dice macOS stesso (di quanto, no). Riguarda CPU e GPU: RAM e SSD non rallentano per questo.
enum Freno: Int { case no, risparmio, calore, grave
    static var adesso: Freno {
        if let p = UserDefaults.standard.object(forKey: "provaFreno") as? Int { return Freno(rawValue: p) ?? .no }
        let i = ProcessInfo.processInfo; return da(i.thermalState, risparmio: i.isLowPowerModeEnabled)
    }
    static func da(_ t: ProcessInfo.ThermalState, risparmio: Bool) -> Freno { t == .critical ? .grave : t == .serious ? .calore : risparmio ? .risparmio : .no }
    var colore: NSColor { self == .risparmio ? .systemGreen : self == .calore ? .systemOrange : .systemRed }
    var testo: String { switch self { case .no: return ""; case .risparmio: return "risparmio energetico"; case .calore: return "frenata dal calore"; case .grave: return "molto frenata dal calore" } }
    /// Il simbolino nell'angolo in basso a destra dell'icona, con un piccolo stacco trasparente intorno.
    func timbra(_ centro: NSPoint, _ lato: CGFloat) {
        guard self != .no else { return }
        let n = self == .risparmio ? "leaf.fill" : "arrow.down", b = bordo(n), i = simbolo(n, 40, colore, self == .risparmio ? .medium : .heavy)
        let k = lato / max(b.width * i.size.width, b.height * i.size.height), w = i.size.width * k, h = i.size.height * k
        let q = NSRect(x: centro.x - (b.minX + b.width / 2) * w, y: centro.y - (b.minY + b.height / 2) * h, width: w, height: h)
        for a in stride(from: 0.0, to: 2 * Double.pi, by: .pi / 6) { i.draw(in: q.offsetBy(dx: CGFloat(cos(a)) * 1.1, dy: CGFloat(sin(a)) * 1.1), from: .zero, operation: .destinationOut, fraction: 1) }
        i.draw(in: q, from: .zero, operation: .sourceOver, fraction: 1)
    }
}

struct Dati {
    var chip = Freno.no
    var pesanti: Set<Voce> = []      // CPU e GPU che lavorano sul serio
    /// La foglia solo sotto carico: con le cose leggere il risparmio energetico non toglie niente. Il calore si segnala sempre.
    func freno(_ v: Voce) -> Freno { v != .cpu && v != .gpu || chip == .risparmio && !pesanti.contains(v) ? .no : chip }
    var caldo: [Voce: Int] = [:], gradi: [Voce: Float] = [:]      // CPU, GPU e SSD; la RAM non ha un sensore affidabile
    var sotto: Set<Voce> = []      // voci sotto sforzo da un po': numeri rossi
    var frecce = false             // scambio in corso in questo momento: frecce sotto al banco di RAM
    var cpu: Double?, gpu: Double?, ram = 0.0, pressione = 1, scambio = 0.0, fuori: Double?, dentro: Double?, libero = 0.0, totale = 1.0, legge: Double?, scrive: Double?, attiva: String?
    var scambia: Bool { (fuori ?? 0) + (dentro ?? 0) >= 1e6 }
    func frazione(_ v: Voce) -> Double? { switch v { case .cpu: return cpu; case .gpu: return gpu; case .ram: return ram / ramTotale; case .scambio: return nil; case .ssd: return 1 - libero / totale } }
    func quantita(_ v: Voce) -> String? { switch v { case .ram: return gbRam(ram); case .scambio: return gbRam(scambio); case .ssd: return gbDisco(totale - libero); default: return nil } }
    /// L'SSD nella barra dice quanto sta lavorando (legge + scrive). Lo spazio libero si legge solo nel menu.
    var lavoroSSD: Double? { legge.flatMap { l in scrive.map { l + $0 } } }
    /// Quello che si legge nella barra: per l'SSD la velocità, per lo scambio i GB, per le altre la percentuale.
    /// Quando CPU, GPU o SSD scaldano, la percentuale si alterna con i gradi, colorati.
    func gradiInBarra(_ v: Voce, quanto: Bool) -> String? { guard quanto, (caldo[v] ?? 0) > 0, let g = gradi[v], g > 0 else { return nil }; return "\(Int(g.rounded()))°" }
    func inBarra(_ v: Voce, quanto: Bool) -> String { if let g = gradiInBarra(v, quanto: quanto) { return g }; if v == .ssd { return lavoroSSD.map(veloce) ?? "–" }; if v != .ram, let q = quantita(v), quanto || v == .scambio { return q }; return frazione(v).map(pct) ?? "–" }
    func aDestra(_ v: Voce) -> String {
        switch v { case .ram: return gbRam(ram).replacingOccurrences(of: " GB", with: "") + " di \(Int((ramTotale / 1_073_741_824).rounded())) GB"
        case .ssd: return gbDisco(libero) + " liberi"; case .scambio: return gbRam(scambio); default: return frazione(v).map(pct) ?? "–" } }
    func nota(_ v: Voce) -> String {
        switch v {
        case .cpu: return attiva.map { "Più attivo: " + $0 } ?? "Più attivo: leggo…"
        case .gpu: return ""
        case .ram: return "Pressione: " + (pressione >= 4 ? "molto alta" : pressione >= 2 ? "alta" : "normale")
        case .scambio:
            guard let f = fuori, let d = dentro else { return "Adesso: leggo…" }
            if !scambia { return "Adesso: fermo" }
            return "Adesso: " + [f >= 1e6 ? "all'SSD " + veloce(f) : nil, d >= 1e6 ? "alla RAM " + veloce(d) : nil].compactMap { $0 }.joined(separator: " · ")
        case .ssd: guard let l = legge, let s = scrive else { return "Legge e scrive: leggo…" }; return "Legge \(veloce(l)) · scrive \(veloce(s))"
        }
    }
    func allerta(_ v: Voce) -> Allerta {
        if sotto.contains(v) { return .grave }
        switch v { case .ram: return pressione >= 4 || sotto.contains(.scambio) ? .grave : pressione >= 2 ? .occhio : .no
        case .scambio: return frecce ? .occhio : .no
        default: return .no } }
    /// Nel menu l'SSD si colora anche quando lo spazio sta finendo.
    func allertaMenu(_ v: Voce) -> Allerta { v != .ssd ? allerta(v) : libero / totale < 0.05 ? .grave : libero / totale < 0.1 ? .occhio : .no }
}

/// "Mostra la più usata o la più calda": sceglie da sola la voce da mettere nella barra.
/// Vince la più usata tra CPU, GPU e RAM, o l'SSD quando legge e scrive tanto da un po'; se CPU, GPU o SSD scaldano, la più calda. Lo scambio entra solo in rosso.
/// Si cambia solo se un'altra voce supera quella mostrata di 5 punti per 4 secondi, così l'icona non balla.
struct PiuAlto {
    var voce = Voce.ram, sfida: Voce?, dal = 0.0
    /// Chi vince, dalla fascia più bassa: 0 = quanto è usata, 20 = calda, 30 = sotto sforzo (rossa), 40 = molto calda.
    /// Tra due voci calde vince quella più oltre la sua soglia; 3 gradi di differenza valgono 0,05, così CPU e GPU non si danno il cambio di continuo.
    static func livello(_ v: Voce, _ d: Dati) -> Double? {
        let c = d.caldo[v] ?? 0, s: (Double, Double) = v == .ssd ? (60, 70) : (85, 100)
        func oltre(_ da: Double) -> Double { min(1, max(0, (Double(d.gradi[v] ?? 0) - da) / 60)) }
        if c >= 2 { return 40 + oltre(s.1) }
        if d.allerta(v) == .grave { return 30 + (d.frazione(v) ?? 1) }
        if c == 1 { return 20 + oltre(s.0) }
        if v == .ssd { return d.pesanti.contains(.ssd) ? 1.2 : nil }      // sopra anche a una CPU al 100% non ancora rossa
        return v == .scambio ? nil : d.frazione(v)
    }
    mutating func scegli(_ d: Dati, _ ora: Double) -> Voce {
        guard let m = Voce.allCases.compactMap({ v in Self.livello(v, d).map { (v, $0) } }).max(by: { $0.1 < $1.1 }), m.0 != voce else { sfida = nil; return voce }
        guard let mio = Self.livello(voce, d) else { voce = m.0; sfida = nil; return voce }      // quella di prima non è più in gara
        if Int(m.1 / 10) > Int(mio / 10) { voce = m.0; sfida = nil; return voce }
        guard m.1 >= mio + 0.05 else { sfida = nil; return voce }
        if sfida != m.0 { sfida = m.0; dal = ora } else if ora - dal >= 3.5 { voce = m.0; sfida = nil }
        return voce
    }
}

final class Lettore {
    var gradiAlle: [Voce: Double] = [:]
    /// Le temperature cambiano piano: ogni voce si legge al massimo ogni 4 secondi.
    func guardaCaldo(_ v: Voce, _ ora: Double) {
        guard let q = [Voce.cpu: Int32(0), .gpu: 1, .ssd: 2][v], ora - (gradiAlle[v] ?? -999) >= 3.9 else { return }
        gradiAlle[v] = ora; let t = temperatura(q); d.gradi[v] = t; d.caldo[v] = livelloCaldo(v, t, prima: d.caldo[v] ?? 0)
    }
    var scambioAlle = -999.0
    static func tieniFrecce(_ scambia: Bool, _ ora: Double, _ alle: inout Double) -> Bool { if scambia { alle = ora }; return ora - alle < 0.9 }
    /// Solo lo scambio, letto ogni mezzo secondo: costa pochissimo e le frecce compaiono e spariscono subito. Vero se è cambiato qualcosa.
    var scambioPrima: (byte: Double, ora: Double)?
    func guardaScambio(_ ora: Double, byte: Double) -> Bool {
        guard let p = scambioPrima, ora - p.ora < 3 else { scambioPrima = (byte, ora); return false }
        guard ora - p.ora >= 0.2 else { return false }
        scambioPrima = (byte, ora)
        let f = Lettore.tieniFrecce((byte - p.byte) / (ora - p.ora) >= 1e6, ora, &scambioAlle)
        defer { d.frecce = f }; return f != d.frecce
    }
    /// CPU oltre il 90%, GPU oltre il 95%, scambio oltre 100 MB/s.
    var sforzi: [Voce: Sforzo] = [.cpu: Sforzo(su: 0.9, giu: 0.8), .gpu: Sforzo(su: 0.95, giu: 0.85), .scambio: Sforzo(su: 100e6, giu: 50e6)]
    /// Lavoro pesante: oltre il 40% per 8 secondi, finché non scende sotto il 25%.
    var carichi: [Voce: Sforzo] = [.cpu: Sforzo(su: 0.4, giu: 0.25), .gpu: Sforzo(su: 0.4, giu: 0.25), .ssd: Sforzo(su: 500e6, giu: 200e6)]      // SSD: oltre 500 MB/s
    var d = Dati(), primaCpu = tacche(), alle = ProcessInfo.processInfo.systemUptime
    var primaMem: (Double, Double, Double)?, primaSSD: (Double, Double, Double)?, primaApp: ([String: Double], Double)?
    /// `tutto` = menu aperto. A menu chiuso si legge solo la voce scelta, o tutte (senza le app) se si mostra la più alta.
    func leggi(_ v: Voce, tutto: Bool, confronto: Bool = false) {
        let ora = ProcessInfo.processInfo.systemUptime
        d.chip = .adesso
        if tutto || confronto || v == .cpu {
            let c = tacche(), n = c.tutte &- primaCpu.tutte
            if n > 0 { d.cpu = Double(c.attive &- primaCpu.attive) / Double(n) }; primaCpu = c
        }
        if tutto || confronto || v == .gpu { d.gpu = gpu() }
        if tutto || confronto || v == .ram || v == .scambio {
            let m = memoria(); d.ram = m.usata; d.pressione = sysctl32("kern.memorystatus_vm_pressure_level"); d.scambio = scambioUsato()
            if let p = primaMem, ora - p.2 >= 0.3 { if ora - p.2 < 15 { d.fuori = max(0, m.versoSSD - p.0) / (ora - p.2); d.dentro = max(0, m.versoRAM - p.1) / (ora - p.2) } }
            primaMem = (m.versoSSD, m.versoRAM, ora)
        }
        for x in Voce.allCases where tutto || confronto || v == x { guardaCaldo(x, ora) }
        if tutto || confronto || v == .cpu { sforzi[.cpu]!.segna(d.cpu, ora); carichi[.cpu]!.segna(d.cpu, ora) }
        if tutto || confronto || v == .gpu { sforzi[.gpu]!.segna(d.gpu, ora); carichi[.gpu]!.segna(d.gpu, ora) }
        if tutto || confronto || v == .ram || v == .scambio { sforzi[.scambio]!.segna(d.fuori.map { $0 + (d.dentro ?? 0) }, ora) }
        if tutto || confronto || v == .ssd {
            if let s = passatiSSD() {
                if let p = primaSSD, ora - p.2 >= 0.3 { d.legge = max(0, s.letti - p.0) / (ora - p.2); d.scrive = max(0, s.scritti - p.1) / (ora - p.2) }
                if primaSSD == nil || ora - primaSSD!.2 >= 0.3 { primaSSD = (s.letti, s.scritti, ora) }
            }
            carichi[.ssd]!.segna(d.lavoroSSD, ora)
        } else { primaSSD = nil; d.legge = nil; d.scrive = nil }
        d.pesanti = Set(carichi.filter { $0.value.rosso }.keys)
        d.sotto = Set(sforzi.filter { $0.value.rosso }.keys)
        if tutto || confronto || v == .ssd { let s = spazio(); d.libero = s.libero; d.totale = s.totale }
        if tutto {
            let u = usoPerApp()
            if let p = primaApp, ora - p.1 >= 0.3, let x = u.map({ ($0.key, $0.value - (p.0[$0.key] ?? $0.value)) }).max(by: { $0.1 < $1.1 }) {
                let f = x.1 / (ora - p.1) / Double(ProcessInfo.processInfo.activeProcessorCount)
                d.attiva = f < 0.005 ? "niente di rilevante" : "\(x.0) · \(pct(f))"
            }
            primaApp = (u, ora)
        } else { primaApp = nil; d.attiva = nil }
    }
    func sysctl32(_ n: String) -> Int { var v: Int32 = 1, s = 4; return sysctlbyname(n, &v, &s, nil, 0) == 0 ? Int(v) : 1 }
}

// MARK: - Disegno

func simbolo(_ n: String, _ dim: CGFloat, _ c: NSColor, _ peso: NSFont.Weight = .medium) -> NSImage {
    NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: dim, weight: peso).applying(.init(paletteColors: [c]))) ?? NSImage()
}
/// I simboli di Apple hanno larghezze e margini diversi: misuro il disegno vero, senza bordi vuoti, così risultano tutti larghi uguali.
var bordi: [String: NSRect] = [:]      // in frazioni dell'immagine, misurati una volta sola
func bordo(_ n: String) -> NSRect {
    if let b = bordi[n] { return b }
    let i = simbolo(n, 40, .black), w = Int(ceil(i.size.width)), h = Int(ceil(i.size.height)); var b = NSRect(x: 0, y: 0, width: 1, height: 1)
    if w > 0, h > 0, let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        i.draw(in: NSRect(x: 0, y: 0, width: w, height: h)); NSGraphicsContext.restoreGraphicsState()
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where (r.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        if x1 >= x0 { b = NSRect(x: Double(x0) / Double(w), y: Double(h - 1 - y1) / Double(h), width: Double(x1 - x0 + 1) / Double(w), height: Double(y1 - y0 + 1) / Double(h)) }
    }
    bordi[n] = b; return b
}
/// Scheda video con due ventole (GPU) e banco di memoria con i contatti (RAM): disegnati a mano su 16 punti, Apple non li ha.
func schedaVideo() {
    let p = NSBezierPath(roundedRect: NSRect(x: 2.1, y: 4.1, width: 13.3, height: 8.8), xRadius: 1.6, yRadius: 1.6); p.lineWidth = 1.2; p.stroke()
    let s = NSBezierPath(); s.lineWidth = 1.2; s.lineCapStyle = .round
    s.move(to: NSPoint(x: 0.6, y: 14)); s.line(to: NSPoint(x: 0.6, y: 2)); s.move(to: NSPoint(x: 0.6, y: 11)); s.line(to: NSPoint(x: 2, y: 11)); s.stroke()
    for x in [5.7, 11.8] {
        let v = NSBezierPath(ovalIn: NSRect(x: x - 2.1, y: 6.4, width: 4.2, height: 4.2)); v.lineWidth = 1; v.stroke()
        NSBezierPath(ovalIn: NSRect(x: x - 0.7, y: 7.8, width: 1.4, height: 1.4)).fill()
    }
    NSRect(x: 4.5, y: 2, width: 6, height: 1.4).fill()
}
/// Il corpo del banco sta sempre alla stessa altezza, quella del numero accanto: quando arrivano le frecce non si muove.
func corpoBanco() {
    let p = NSBezierPath(roundedRect: NSRect(x: 0.6, y: 5.1, width: 14.8, height: 6.9), xRadius: 1.4, yRadius: 1.4); p.lineWidth = 1.2; p.stroke()
    for x in [2.7, 6.7, 10.7] { NSBezierPath(roundedRect: NSRect(x: x, y: 6.8, width: 2.6, height: 3.5), xRadius: 0.5, yRadius: 0.5).fill() }
}
func bancoRam() {
    corpoBanco()
    for x in [1.6, 3.4, 5.2, 9.2, 11.0, 12.8] { NSRect(x: x, y: 2.8, width: 1.1, height: 2).fill() }
}
/// Mentre scambia dati con l'SSD: al posto dei contatti due frecce che escono.
func bancoConFrecce(_ corpo: NSColor, _ frecce: NSColor) {
    corpo.set(); corpoBanco(); frecce.set()
    // punte piene e asta spessa: in piccolo si vedono molto meglio delle frecce sottili
    for (punta, base) in [(0.0, 4.4), (16.0, 11.6)] {
        let t = NSBezierPath(); t.move(to: NSPoint(x: punta, y: 1.95)); t.line(to: NSPoint(x: base, y: 3.9)); t.line(to: NSPoint(x: base, y: 0)); t.close(); t.fill()
    }
    NSRect(x: 4, y: 1.1, width: 8, height: 1.7).fill()
}
/// L'icona di una voce, grande `lato` nel verso più lungo e centrata in un quadrato.
func icona(_ v: Voce, _ lato: CGFloat, _ c: NSColor, frecce: NSColor? = nil) -> NSImage {
    if v == .gpu || v == .ram {
        return NSImage(size: NSSize(width: lato, height: lato), flipped: false) { _ in
            NSGraphicsContext.current?.cgContext.scaleBy(x: lato / 16, y: lato / 16); c.set(); if v == .gpu { schedaVideo() } else if let f = frecce { bancoConFrecce(c, f) } else { bancoRam() }; return true
        }
    }
    let b = bordo(v.simbolo), i = simbolo(v.simbolo, 40, c), k = lato / max(b.width * i.size.width, b.height * i.size.height), w = i.size.width * k, h = i.size.height * k
    return NSImage(size: NSSize(width: lato, height: lato), flipped: false) { _ in
        i.draw(in: NSRect(x: (lato - b.width * w) / 2 - b.minX * w, y: (lato - b.height * h) / 2 - b.minY * h, width: w, height: h)); return true
    }
}
/// L'icona su 16 x 22 punti con tre ondine sopra. Il corpo resta centrato a metà altezza, cioè sul numero accanto.
func iconaCalda(_ v: Voce, _ c: NSColor, _ livello: Int) -> NSImage {
    NSImage(size: NSSize(width: 16, height: 22), flipped: false) { _ in
        let lato: CGFloat = v == .cpu ? 12.5 : 15, alta = (v == .cpu ? 16 : v == .gpu ? 12.6 : 12) * lato / 16
        icona(v, lato, c).draw(in: NSRect(x: (16 - lato) / 2, y: 11 - lato / 2, width: lato, height: lato))
        (livello >= 2 ? NSColor.systemRed : .systemOrange).set()
        let y = 11 + alta / 2 + 1.2, h = 21.3 - y
        for x in [3.8, 8, 12.2] as [CGFloat] {
            let p = NSBezierPath(); p.lineWidth = 1.3; p.lineCapStyle = .round; p.move(to: NSPoint(x: x, y: y))
            p.curve(to: NSPoint(x: x, y: y + h), controlPoint1: NSPoint(x: x + 2.2, y: y + h * 0.36), controlPoint2: NSPoint(x: x - 2.2, y: y + h * 0.64)); p.stroke()
        }
        return true
    }
}
let latoBarra: CGFloat = 16, latoMenu: CGFloat = 18
/// Tutti i valori usano la variante stretta (condensed), con le cifre larghe uguali.
func stretto(_ dim: CGFloat, _ peso: NSFont.Weight) -> NSFont {
    let f = NSFont.systemFont(ofSize: dim, weight: peso, width: .condensed)
    let d = f.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
    return NSFont(descriptor: d, size: dim) ?? f
}
let carattere = stretto(12, .medium), carattereMenu = stretto(13, .semibold)
/// Icona e valore. La larghezza è quella del testo più lungo possibile: alternando non si muove niente.
func iconaBarra(_ v: Voce, _ d: Dati, quanto: Bool, colore: NSColor? = nil) -> NSImage {
    let allerta = d.allerta(v).colore, c = allerta ?? colore ?? .black
    func largo(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: carattere]).width) }
    let massimo = v == .scambio ? "88,8 GB" : v == .ssd ? "888 MB/s" : "100%"
        let t = d.inBarra(v, quanto: quanto), tinta = d.gradiInBarra(v, quanto: quanto) == nil ? c : (d.caldo[v] ?? 0) >= 2 ? .systemRed : .systemOrange, w = max(largo(massimo), largo(t), v == .scambio ? 0 : largo("100%"), v == .scambio || v == .ram ? 0 : largo("100°")), i = icona(v, latoBarra, c, frecce: d.frecce ? allerta ?? .systemOrange : nil)
    let img = NSImage(size: NSSize(width: latoBarra + 5 + w, height: 22), flipped: false) { _ in
        i.draw(in: NSRect(x: 0, y: (22 - i.size.height) / 2, width: i.size.width, height: i.size.height))
        d.freno(v).timbra(NSPoint(x: latoBarra - 1.6, y: 5.2), 8.4)
        let a = NSAttributedString(string: t, attributes: [.font: carattere, .foregroundColor: tinta]); a.draw(at: NSPoint(x: latoBarra + 5, y: (22 - a.size().height) / 2)); return true
    }
    img.isTemplate = allerta == nil && colore == nil; return img
}

final class Riga: NSView {
    let voce: Voce, scegli: (Voce) -> Void
    var dati = Dati() { didSet { needsDisplay = true; setAccessibilityLabel(voce.nome + ", " + dati.aDestra(voce)) } }
    var scelta = false { didSet { needsDisplay = true; setAccessibilityValue(scelta ? "nella barra" : "") } }
    var sopra = false { didSet { needsDisplay = true } }
    static let largo: CGFloat = 300
    static func alta(_ v: Voce) -> CGFloat { v == .gpu ? 42 : v == .scambio ? 44 : 58 }
    init(_ v: Voce, _ f: @escaping (Voce) -> Void) {
        voce = v; scegli = f; super.init(frame: NSRect(x: 0, y: 0, width: Riga.largo, height: Riga.alta(v)))
        autoresizingMask = .width; setAccessibilityElement(true); setAccessibilityRole(.button); toolTip = "Clicca per vedere \(v.nome) nella barra"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func mouseEntered(with e: NSEvent) { sopra = true }
    override func mouseExited(with e: NSEvent) { sopra = false }
    override func mouseUp(with e: NSEvent) { scegli(voce) }
    override func accessibilityPerformPress() -> Bool { scegli(voce); return true }
    override func draw(_ r: NSRect) {
        if sopra { NSColor.labelColor.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill() }
        let c = dati.allertaMenu(voce).colore, forte = NSColor.labelColor, x: CGFloat = 46, fine = bounds.width - 16
        let caldo = dati.caldo[voce] ?? 0; var i = caldo > 0 ? iconaCalda(voce, c ?? forte, caldo) : icona(voce, latoMenu, c ?? forte, frecce: dati.frecce ? c ?? .systemOrange : nil)
        if caldo > 0 { i.size = NSSize(width: latoMenu, height: 22 * latoMenu / 16) }
        let freno = dati.freno(voce)
        if freno != .no { let sotto = i; i = NSImage(size: NSSize(width: 26, height: i.size.height), flipped: false) { q in
            sotto.draw(in: NSRect(x: 13 - sotto.size.width / 2, y: 0, width: sotto.size.width, height: sotto.size.height)); freno.timbra(NSPoint(x: 21, y: q.midY - 6), 9); return true } }
        let f = NSFont.menuFont(ofSize: 13)
        let centro = 8 + f.ascender - f.capHeight / 2      // il centro delle lettere maiuscole e delle cifre: icona e spunta stanno lì
        i.draw(in: NSRect(x: 26 - i.size.width / 2, y: centro - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let n = NSAttributedString(string: voce.nome, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: forte]); n.draw(at: NSPoint(x: x, y: 8))
        if scelta { let s = simbolo("checkmark", 10, .controlAccentColor); s.draw(in: NSRect(x: x + n.size().width + 7, y: centro - s.size.height / 2, width: s.size.width, height: s.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        if freno != .no { let t = NSAttributedString(string: freno.testo, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: freno.colore]); t.draw(at: NSPoint(x: x + n.size().width + (scelta ? 24 : 9), y: 9.5)) }
        let d = NSAttributedString(string: dati.aDestra(voce), attributes: [.font: carattereMenu, .foregroundColor: c ?? forte]); d.draw(at: NSPoint(x: fine - d.size().width, y: 8))
        var y: CGFloat = 27
        if voce != .scambio {
            let b = NSRect(x: x, y: 29, width: fine - x, height: 5)
            forte.withAlphaComponent(0.18).setFill(); NSBezierPath(roundedRect: b, xRadius: 2.5, yRadius: 2.5).fill()
            if let f = dati.frazione(voce), f > 0 { (c ?? .controlAccentColor).setFill(); NSBezierPath(roundedRect: NSRect(x: b.minX, y: b.minY, width: max(5, b.width * min(1, f)), height: 5), xRadius: 2.5, yRadius: 2.5).fill() }
            y = 38
        }
        let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingTail
        NSAttributedString(string: dati.nota(voce), attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: forte.withAlphaComponent(0.8), .paragraphStyle: p]).draw(in: NSRect(x: x, y: y, width: fine - x, height: 15))
    }
}

/// L'interruttore "Mostra la più usata o la più calda": cliccandolo il menu resta aperto.
final class RigaOpzione: NSView {
    let premi: () -> Void
    var accesa = false { didSet { needsDisplay = true; setAccessibilityValue(accesa ? "attivo" : "spento") } }
    var sopra = false { didSet { needsDisplay = true } }
    init(_ f: @escaping () -> Void) {
        premi = f; super.init(frame: NSRect(x: 0, y: 0, width: Riga.largo, height: 30))
        autoresizingMask = .width; setAccessibilityElement(true); setAccessibilityRole(.checkBox); setAccessibilityLabel("Mostra la più usata o la più calda")
        toolTip = "Nella barra compare da sola la voce più usata tra CPU, GPU e RAM.\nSe CPU, GPU o SSD scaldano, passa davanti la più calda.\nLo scambio compare solo in rosso, l'SSD anche quando legge e scrive tanto."
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func mouseEntered(with e: NSEvent) { sopra = true }
    override func mouseExited(with e: NSEvent) { sopra = false }
    override func mouseUp(with e: NSEvent) { premi() }
    override func accessibilityPerformPress() -> Bool { premi(); return true }
    override func draw(_ r: NSRect) {
        if sopra { NSColor.labelColor.withAlphaComponent(0.1).setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill() }
        let f = NSFont.menuFont(ofSize: 13), centro = 7 + f.ascender - f.capHeight / 2
        func metti(_ i: NSImage, _ x: CGFloat) { i.draw(in: NSRect(x: x - i.size.width / 2, y: centro - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        metti(simbolo(accesa ? "circle.fill" : "circle", 15, accesa ? .controlAccentColor : NSColor.labelColor.withAlphaComponent(0.8)), 26)
        if accesa { metti(simbolo("checkmark", 8, .white), 26) }
        NSAttributedString(string: "Mostra la più usata o la più calda", attributes: [.font: f, .foregroundColor: NSColor.labelColor]).draw(at: NSPoint(x: 46, y: 7))
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength), menu = NSMenu(), lettore = Lettore(), pref = UserDefaults.standard
    var righe: [Riga] = [], timer: Timer?, rapido: Timer?, aperto = false, chiave = "", accesa: NSMenuItem!, opzione: RigaOpzione!, gara = PiuAlto()
    var automatica: Bool { get { pref.bool(forKey: "piuAlto") } set { pref.set(newValue, forKey: "piuAlto") } }
    /// La voce mostrata adesso: quella scelta, o la più alta.
    var mostrata: Voce { automatica ? gara.voce : voce }
    var voce: Voce { get { Voce(rawValue: pref.string(forKey: "voce") ?? "") ?? .ram } set { pref.set(newValue.rawValue, forKey: "voce") } }
    func applicationDidFinishLaunching(_ n: Notification) {
        pref.register(defaults: ["login": true])
        if pref.bool(forKey: "login"), SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        item.autosaveName = "RisorseMac"; item.button?.imagePosition = .imageOnly
        menu.delegate = self; menu.autoenablesItems = false
        let t = NSMenuItem(title: "", action: nil, keyEquivalent: ""); t.isEnabled = false
        t.attributedTitle = NSAttributedString(string: "Clicca una voce per vederla nella barra", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor.withAlphaComponent(0.8)]); menu.addItem(t)
        for v in Voce.allCases {
            let r = Riga(v) { [weak self] in self?.scegli($0) }; righe.append(r)
            let m = NSMenuItem(title: v.nome, action: nil, keyEquivalent: ""); m.view = r; menu.addItem(m)
        }
        menu.addItem(.separator())
        opzione = RigaOpzione { [weak self] in guard let s = self else { return }; s.automatica.toggle(); if s.automatica { s.gara = PiuAlto(voce: s.voce) }; s.giro() }
        let o = NSMenuItem(title: "Mostra la più usata o la più calda", action: nil, keyEquivalent: ""); o.view = opzione; menu.addItem(o)
        menu.addItem(.separator())
        accesa = NSMenuItem(title: "Apri all'accensione del Mac", action: #selector(login), keyEquivalent: ""); accesa.target = self; menu.addItem(accesa)
        let e = NSMenuItem(title: "Chiudi", action: #selector(esci), keyEquivalent: ""); e.target = self; menu.addItem(e)
        item.menu = menu
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.timer?.invalidate(); self?.timer = nil; self?.rapido?.invalidate(); self?.rapido = nil }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.avvia() }
        for n in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {      // si vede subito, senza aspettare il giro
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.giro() }
        }
        giro(); avvia()
    }
    /// Ogni 2 s, 4 a batteria, 1 col menu aperto; a schermo spento niente.
    var ogni: Double { aperto ? 1 : aBatteria ? 4 : 2 }
    func avvia() {
        timer?.invalidate(); let o = ogni
        let t = Timer(timeInterval: o, repeats: true) { [weak self] _ in guard let s = self else { return }; s.giro(); if s.ogni != o { s.avvia() } }
        t.tolerance = o * 0.1; RunLoop.main.add(t, forMode: .common); timer = t
        rapido?.invalidate()
        let q = Timer(timeInterval: aBatteria ? 1 : 0.5, repeats: true) { [weak self] _ in
            guard let s = self, s.aperto || s.mostrata == .ram || s.mostrata == .scambio else { return }
            let m = memoria(); if s.lettore.guardaScambio(ProcessInfo.processInfo.systemUptime, byte: m.versoSSD + m.versoRAM) { s.mostra() }
        }
        q.tolerance = 0.05; RunLoop.main.add(q, forMode: .common); rapido = q
    }
    func giro() {
        lettore.leggi(voce, tutto: aperto, confronto: automatica)
        if automatica { _ = gara.scegli(lettore.d, ProcessInfo.processInfo.systemUptime) }
        mostra()
    }
    func mostra() {
        let v = mostrata
        if aperto { opzione.accesa = automatica; for r in righe { r.dati = lettore.d; if r.scelta != (r.voce == v) { r.scelta = r.voce == v } } }
        let d = lettore.d, quanto = Int(Date().timeIntervalSince1970 / 4) % 2 == 1      // 4 secondi a testa
        let caldo = d.caldo[v] ?? 0, conFrecce = (caldo > 0 || d.freno(v) != .no || (v == .ram && d.frecce)) && d.allerta(v) == .no      // icona a due colori: il bianco o nero lo scelgo io
        let k = "\(d.freno(v).rawValue)\(caldo)\(v == .ram && d.frecce)\(conFrecce ? item.button?.effectiveAppearance.name.rawValue ?? "" : "")|\(automatica)|\(v)|\(d.inBarra(v, quanto: quanto))|\(d.allerta(v))"
        guard k != chiave, let b = item.button else { return }
        var colore: NSColor?
        if conFrecce { b.effectiveAppearance.performAsCurrentDrawingAppearance { colore = NSColor(cgColor: NSColor.labelColor.cgColor) } }
        chiave = k; b.image = iconaBarra(v, d, quanto: quanto, colore: colore)
        let t = v == .ssd ? "SSD: " + d.nota(.ssd).prefix(1).lowercased() + d.nota(.ssd).dropFirst() : v.nome + ": " + [d.frazione(v).map(pct), d.quantita(v)].compactMap { $0 }.joined(separator: " · ") + (d.freno(v) == .no ? "" : "\n" + d.freno(v).testo.prefix(1).uppercased() + d.freno(v).testo.dropFirst()); b.toolTip = t; b.setAccessibilityLabel(t)
    }
    func scegli(_ v: Voce) { voce = v; automatica = false; giro() }      // chi clicca una voce vuole quella
    func menuWillOpen(_ m: NSMenu) {
        aperto = true; accesa.state = SMAppService.mainApp.status == .enabled ? .on : .off
        giro(); avvia()
        let t = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in if self?.aperto == true { self?.giro() } }; RunLoop.main.add(t, forMode: .common)      // le velocità servono due letture
    }
    func menuDidClose(_ m: NSMenu) { aperto = false; righe.forEach { $0.sopra = false }; opzione.sopra = false; nomiProcessi = [:]; avvia() }
    @objc func login() {
        let on = SMAppService.mainApp.status == .enabled
        if on { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() }
        pref.set(!on, forKey: "login")
    }
    @objc func esci() { NSApp.terminate(nil) }
}

let args = CommandLine.arguments
if args.count >= 2, args[1] == "--dati" {      // prova: due letture a 2 secondi
    let l = Lettore(); l.leggi(.cpu, tutto: true); Thread.sleep(forTimeInterval: 2)
    let a = Date(); l.leggi(.cpu, tutto: true); let ms = Date().timeIntervalSince(a) * 1000
    for v in Voce.allCases { print(v.nome, "|", l.d.inBarra(v, quanto: false), "|", l.d.inBarra(v, quanto: true), "|", l.d.aDestra(v), "|", l.d.nota(v), "|", l.d.allerta(v)) }
    print(l.d.gradi.map { "\($0.key) \($0.value) °C, livello \(l.d.caldo[$0.key] ?? 0)" }.joined(separator: " | "))
    for q in 0..<3 { let a = Date(); _ = temperatura(Int32(q)); print(String(format: "sensori %d: %.1f ms", q, Date().timeIntervalSince(a) * 1000)) }
    if args.contains("carico") { for _ in 0..<10 { Thread.sleep(forTimeInterval: 1); l.leggi(.cpu, tutto: false, confronto: true) }; print("carico: CPU", l.d.cpu.map(pct) ?? "-", "· foglia su:", Voce.allCases.filter { l.d.freno($0) == .risparmio }.map { $0.nome }) }
    print(String(format: "lettura completa: %.1f ms", ms)); exit(0)
}
if args.count >= 2, args[1] == "--piu-alto" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    var d = Dati(); d.totale = 100; d.libero = 7; d.cpu = 0.1; d.gpu = 0.05; d.ram = ramTotale * 0.65; d.scambio = 13e9
    var g = PiuAlto(voce: .cpu); _ = g.scegli(d, 0); ok("subito dopo resta CPU", g.voce == .cpu); _ = g.scegli(d, 2); _ = g.scegli(d, 4); ok("dopo 4 s passa a RAM (65%), non all'SSD al 93%", g.voce == .ram)
    d.cpu = 0.68; for t in stride(from: 6.0, to: 30, by: 2) { _ = g.scegli(d, t) }; ok("CPU sopra di soli 3 punti: resta RAM", g.voce == .ram)
    d.cpu = 0.9; _ = g.scegli(d, 30); d.cpu = 0.3; _ = g.scegli(d, 32); _ = g.scegli(d, 34); ok("picco di CPU: resta RAM", g.voce == .ram)
    d.cpu = 0.9; for t in [40.0, 42, 44] { _ = g.scegli(d, t) }; ok("CPU alta 4 s: passa a CPU", g.voce == .cpu)
    d.libero = 4; for t in [46.0, 48, 50] { _ = g.scegli(d, t) }; ok("SSD quasi pieno: non compare nella barra", g.voce == .cpu)
    d.pesanti = [.ssd]; for t in [52.0, 54, 56] { _ = g.scegli(d, t) }; ok("SSD al lavoro: passa davanti", g.voce == .ssd); d.pesanti = []; _ = g.scegli(d, 58); ok("SSD fermo: torna la più alta", g.voce == .cpu)
    d.sotto = [.scambio]; _ = g.scegli(d, 60); ok("scambio in rosso: subito davanti", g.voce == .scambio)
    var h = Dati(); h.totale = 100; h.libero = 50; h.cpu = 0.4; h.gpu = 0.3; h.ram = ramTotale * 0.7; var c = PiuAlto(voce: .ram)
    func passa(_ a: Double, _ b: Double) { for t in stride(from: a, to: b, by: 2) { _ = c.scegli(h, t) } }
    h.caldo = [.gpu: 1]; h.gradi = [.gpu: 87, .cpu: 80]; passa(0, 1); ok("GPU calda (87°): subito davanti alla RAM al 70%", c.voce == .gpu)
    h.caldo = [.gpu: 1, .cpu: 1]; h.gradi = [.gpu: 87, .cpu: 88]; passa(2, 12); ok("CPU più calda di 1 solo grado: resta GPU", c.voce == .gpu)
    h.gradi[.cpu] = 94; passa(12, 14); ok("CPU più calda di 7 gradi: aspetta 4 s", c.voce == .gpu); passa(14, 20); ok("poi passa a CPU", c.voce == .cpu)
    h.caldo[.ssd] = 2; h.gradi[.ssd] = 71; passa(20, 21); ok("SSD molto caldo (71°): subito davanti", c.voce == .ssd)
    h.caldo = [.gpu: 1]; h.libero = 2; passa(22, 23); h.pesanti = [.ssd]; passa(23, 24); h.pesanti = []; ok("SSD al lavoro: non copre la GPU calda", c.voce == .gpu)
    h.sotto = [.cpu]; h.cpu = 0.97; passa(24, 25); ok("CPU sotto sforzo: davanti alla GPU appena calda", c.voce == .cpu)
    h.caldo = [.gpu: 2]; h.gradi[.gpu] = 101; passa(26, 27); ok("GPU molto calda: davanti a tutto", c.voce == .gpu)
    h.caldo = [:]; h.sotto = []; h.cpu = 0.4; h.libero = 50; passa(28, 34); ok("tutto fresco: torna la più usata, RAM", c.voce == .ram)
    let l = Set([Voce.cpu, .gpu, .ram].flatMap { v in [true, false].map { iconaBarra(v, d, quanto: $0).size.width } }); ok("stessa larghezza per CPU, GPU e RAM: \(l)", l.count == 1); 
    var y = Dati(); y.cpu = 0.78; y.gradi = [.cpu: 92.4]; ok("CPU fresca: solo percentuale", y.inBarra(.cpu, quanto: true) == "78%"); y.caldo = [.cpu: 1]
    ok("CPU calda: 78% e 92° si alternano, nel menu resta 78%", y.inBarra(.cpu, quanto: false) == "78%" && y.inBarra(.cpu, quanto: true) == "92°" && y.aDestra(.cpu) == "78%")
    let lc = Set([(Float(85), true), (104, true), (104, false)].map { g, q -> CGFloat in y.gradi[.cpu] = g; return iconaBarra(.cpu, y, quanto: q).size.width }); ok("con i gradi la larghezza non cambia: \(lc)", lc.count == 1)
    ok("RAM solo in percentuale", d.inBarra(.ram, quanto: true) == "65%" && d.aDestra(.ram).contains("GB")); exit(0)
}
if args.count >= 2, args[1] == "--soglie" {
    func ok(_ n: String, _ b: Bool) { print(b ? "OK " : "ERR", n) }
    func corri(_ v: [Double]) -> Bool { var s = Sforzo(su: 0.9, giu: 0.8); for (i, x) in v.enumerated() { s.segna(x, Double(i) * 2) }; return s.rosso }
    ok("picco di 4 s: normale", !corri([0.2, 0.99, 0.99, 0.3])); ok("alta da 8 s: rossa", corri([0.95, 0.95, 0.95, 0.95, 0.95])); ok("scende all'85%: resta rossa", corri([0.95, 0.95, 0.95, 0.95, 0.95, 0.85]))
    ok("scende al 50%: normale", !corri([0.95, 0.95, 0.95, 0.95, 0.95, 0.5])); ok("sempre all'85%: normale", !corri(Array(repeating: 0.85, count: 20)))
    var s = Sforzo(su: 0.9, giu: 0.8); s.segna(0.95, 0); s.segna(0.95, 60); ok("dopo una pausa riparte da capo", !s.rosso)
    var d = Dati(); d.libero = 20; d.totale = 100; ok("SSD 20% libero: normale", d.allertaMenu(.ssd) == .no); d.libero = 7; ok("SSD 7%: arancione nel menu", d.allertaMenu(.ssd) == .occhio); d.libero = 4; ok("SSD 4%: rosso nel menu, normale nella barra", d.allertaMenu(.ssd) == .grave && d.allerta(.ssd) == .no)
    d.legge = 300e6; d.scrive = 50e6; ok("SSD: nella barra la velocità, nel menu i GB liberi", d.inBarra(.ssd, quanto: true) == "350 MB/s" && d.inBarra(.ssd, quanto: false) == "350 MB/s" && d.aDestra(.ssd).hasSuffix("liberi"))
    let ls = Set([0, 9e6, 350e6, 999e6, 7.4e9].map { x -> CGFloat in d.legge = x; d.scrive = 0; return iconaBarra(.ssd, d, quanto: false).size.width }); ok("SSD: larghezza ferma \(ls)", ls.count == 1)
    ok("RAM normale", d.allerta(.ram) == .no); d.pressione = 2; ok("RAM pressione alta: arancione", d.allerta(.ram) == .occhio); d.sotto = [.scambio]; ok("e scambio forte: rossa", d.allerta(.ram) == .grave && d.allerta(.scambio) == .grave)
    d.pressione = 1; ok("scambio forte anche con pressione normale: RAM rossa", d.allerta(.ram) == .grave)
    ok("freno: a posto, caldo leggero, serio, critico", [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical].map { Freno.da($0, risparmio: false) } == [.no, .no, .calore, .grave])
    ok("freno: risparmio, e il calore vince", Freno.da(.nominal, risparmio: true) == .risparmio && Freno.da(.serious, risparmio: true) == .calore)
    var z = Dati(); z.cpu = 0.5; z.gpu = 0.5; let largo = iconaBarra(.cpu, z, quanto: false).size.width; z.chip = .calore
    ok("freno: solo su CPU e GPU, senza cambiare larghezza", Voce.allCases.filter { z.freno($0) != .no } == [.cpu, .gpu] && iconaBarra(.cpu, z, quanto: false).size.width == largo)
    z.chip = .risparmio; ok("foglia: Mac tranquillo, niente", z.freno(.cpu) == .no && z.freno(.gpu) == .no); z.pesanti = [.gpu]; ok("foglia: solo su quella che lavora", z.freno(.gpu) == .risparmio && z.freno(.cpu) == .no)
    let l = Lettore(); var byte = 0.0, tempi: [String] = []
    for k in 0..<20 { let ora = Double(k) * 0.5; if k > 4 && k <= 10 { byte += 5e6 }; if l.guardaScambio(ora, byte: byte) { tempi.append("\(ora) \(l.d.frecce)") } }      // scambio vero da 2 a 5 secondi
    ok("frecce entro mezzo secondo dall'inizio e un secondo dalla fine: \(tempi)", tempi == ["2.5 true", "6.0 false"])
    ok("84° normale, 85° caldo, 100° molto caldo", [84, 85, 100].map { livelloCaldo(.cpu, $0, prima: 0) } == [0, 1, 2]); ok("ondine: 83° restano, 82° spariscono", livelloCaldo(.gpu, 83, prima: 1) == 1 && livelloCaldo(.gpu, 82, prima: 1) == 0)
    ok("da molto caldo a 98° resta, a 96° torna caldo", livelloCaldo(.cpu, 98, prima: 2) == 2 && livelloCaldo(.cpu, 96, prima: 2) == 1); ok("SSD 59°, 60°, 70°", [59, 60, 70].map { livelloCaldo(.ssd, $0, prima: 0) } == [0, 1, 2]); ok("sensore illeggibile: niente ondine", livelloCaldo(.cpu, 0, prima: 0) == 0)
    let l2 = Lettore(); _ = l2.guardaScambio(0, byte: 0); ok("pochi KB: niente frecce", !l2.guardaScambio(0.5, byte: 100_000) && !l2.d.frecce)
    d.sotto = []; d.pressione = 4; ok("RAM molto alta: rossa", d.allerta(.ram) == .grave); exit(0)
}
if args.count >= 3, args[1] == "--anteprima" {
    _ = NSApplication.shared; let l = Lettore(); l.leggi(.cpu, tutto: true); Thread.sleep(forTimeInterval: 1); l.leggi(.cpu, tutto: true)
    if args.count > 3, let q = args.last, q.hasPrefix("freno") { l.d.chip = Freno(rawValue: Int(q.dropFirst(5)) ?? 1) ?? .no; l.d.pesanti = [.cpu, .gpu]; if q != "freno1" { l.d.caldo = [.cpu: 2, .gpu: 1]; l.d.gradi = [.cpu: 103, .gpu: 92] } }
    else if args.count > 3, args[3].hasPrefix("caldo") { let n = args[3] == "caldo2" ? 2 : 1; l.d.caldo = [.cpu: n, .gpu: n, .ssd: n]; l.d.gradi = n == 2 ? [.cpu: 103, .gpu: 101, .ssd: 72] : [.cpu: 92, .gpu: 88, .ssd: 63] }
    else if args.count > 3, args[3] == "scambio" { l.d.fuori = 30e6; l.d.dentro = 4e6; l.d.frecce = true }
    else if args.count > 3 { l.d.frecce = true; l.d.cpu = 0.97; l.d.gpu = 0.99; l.d.pressione = 4; l.d.ram = 22.6 * 1_073_741_824; l.d.fuori = 420e6; l.d.dentro = 90e6; l.d.libero = 18e9; l.d.attiva = "Final Cut Pro · 71%"; l.d.sotto = [.cpu, .gpu, .scambio] }      // tutto sotto sforzo
    let W: CGFloat = 660, alto = Voce.allCases.reduce(0) { $0 + Riga.alta($1) }, H = alto + 260
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int(H * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    for (n, (nome, f, t)) in [(NSAppearance.Name.darkAqua, 0.16, NSColor.white), (.aqua, 0.95, NSColor.black)].enumerated() {
        let x = CGFloat(n) * W / 2, asp = NSAppearance(named: nome)!
        NSColor(white: f, alpha: 1).setFill(); NSRect(x: x, y: 0, width: W / 2, height: H).fill()
        for (k, v) in Voce.allCases.enumerated() { for q in 0..<2 { iconaBarra(v, l.d, quanto: q == 1, colore: t).draw(at: NSPoint(x: x + 20 + CGFloat(q) * 120, y: H - 40 - CGFloat(k) * 36), from: .zero, operation: .sourceOver, fraction: 1) } }
        let op = RigaOpzione {}; op.appearance = asp; op.accesa = n == 0
        let ro = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        ro.size = op.bounds.size; op.cacheDisplay(in: op.bounds, to: ro); ro.draw(in: NSRect(x: x + 15, y: 4, width: 300, height: 30), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        var y = alto + 40
        for v in Voce.allCases {
            let r = Riga(v) { _ in }; r.appearance = asp; r.dati = l.d; r.scelta = v == .ram; y -= r.bounds.height
            let rr = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.bounds.width * 2), pixelsHigh: Int(r.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rr.size = r.bounds.size; r.cacheDisplay(in: r.bounds, to: rr); rr.draw(in: NSRect(x: x + 15, y: y, width: r.bounds.width, height: r.bounds.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2])); exit(0)
}
let app = NSApplication.shared, delegato = App()
app.delegate = delegato; app.setActivationPolicy(.accessory); app.run()
