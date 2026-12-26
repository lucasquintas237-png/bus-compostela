import SwiftUI
import UserNotifications
import ActivityKit
import BackgroundTasks
import MapKit

/* Avisos de llegada en iPhone.
   iOS no deja a una app consultar STELA cuando quiera en segundo plano, así que:
   - el aviso se programa para el minuto calculado con el tiempo de STELA, y se recalcula cada vez que la app
     está abierta o iOS le da un rato en segundo plano;
   - una actividad en directo enseña la cuenta atrás en la pantalla bloqueada y la Dynamic Island;
   - los avisos semanales te recuerdan mirar tu bus a la hora que elijas (al tocarlos se abre la parada). */

struct PedidoAviso: Identifiable { let id = UUID(); let parada: Parada; let linea: Llegada }

struct AvisoActivo: Codable, Identifiable, Hashable {
    var id = UUID()
    let paradaId: Int, parada: String
    let lineaId: Int, sinoptico: String, estilo: String, destino: String
    var antes: Int               // minutos antes de que llegue
    var andando: Bool            // "sal a tiempo": antes = minutos andando + margen
    var llega: Date
    var desde = Date()
    var distInicial: Double?     // metros del bus a tu parada al crear el aviso
    var llegaInicial: Date?      // hora de llegada prevista al crear el aviso (para saber si va con retraso)
    var retrasoAvisado: Int?     // minutos de retraso que ya te dijimos (solo se vuelve a avisar si empeora)
    var incidenciasVistas: [String]?
    var minInicial = 1
}

struct AvisoSemanal: Codable, Identifiable, Hashable {
    var id = UUID()
    let paradaId: Int, parada: String
    let lineaId: Int, sinoptico: String, estilo: String
    var hora: Int, minuto: Int
    var dias: [Int]              // 1 = domingo … 7 = sábado (como Calendar)
    var texto: String {
        let n = ["", "D", "L", "M", "X", "J", "V", "S"]
        let d = dias.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }.map { n[$0] }.joined(separator: " ")
        return String(format: "%@ · %02d:%02d", d, hora, minuto)
    }
}

@MainActor final class Alertas: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Alertas()
    weak var nav: Navegacion?
    @Published var pidiendo: PedidoAviso?
    @Published var activos: [AvisoActivo] = [] { didSet { guardar() } }
    @Published var semanales: [AvisoSemanal] = [] { didSet { guardar() } }

    override init() {
        super.init()
        let d = UserDefaults.standard
        if let a = d.data(forKey: "avisosActivos"), let l = try? JSONDecoder().decode([AvisoActivo].self, from: a) { activos = l.filter { $0.llega > Date().addingTimeInterval(-300) } }
        aplicarCancelados()
        // cancelado desde la Dynamic Island o la pantalla bloqueada con la app abierta
        NotificationCenter.default.addObserver(forName: .avisoCancelado, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.aplicarCancelados() }
        }
        if let a = d.data(forKey: "avisosSemanales"), let l = try? JSONDecoder().decode([AvisoSemanal].self, from: a) { semanales = l }
    }
    private func guardar() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(activos), forKey: "avisosActivos")
        d.set(try? JSONEncoder().encode(semanales), forKey: "avisosSemanales")
    }

    func pedir(parada: Parada, linea: Llegada) { pidiendo = PedidoAviso(parada: parada, linea: linea) }

    func permiso() async -> Bool {
        let c = UNUserNotificationCenter.current()
        let s = await c.notificationSettings()
        if s.authorizationStatus == .authorized || s.authorizationStatus == .provisional { return true }
        return (try? await c.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    // MARK: aviso para el próximo bus

    func crear(_ p: PedidoAviso, antes: Int, andando: Bool) async -> Bool {
        guard await permiso() else { return false }
        let a = AvisoActivo(paradaId: p.parada.id, parada: p.parada.nombre, lineaId: p.linea.id, sinoptico: p.linea.sinoptico,
                            estilo: p.linea.estilo ?? "#607d8b", destino: p.linea.nombre, antes: antes, andando: andando,
                            llega: Date().addingTimeInterval(Double(p.linea.min) * 60))
        var b = a
        b.minInicial = max(1, p.linea.min)
        activos.removeAll { $0.paradaId == b.paradaId && $0.lineaId == b.lineaId }
        let (st, dist) = await estado(b, minutos: p.linea.min)
        b.distInicial = dist
        b.llegaInicial = b.llega
        b.retrasoAvisado = 0
        b.incidenciasVistas = ((try? await API.get("incidencias?lang=es", as: [Incidencia].self)) ?? [])
            .filter { $0.lineas.contains { $0.sinoptico == b.sinoptico } }.map(\.id)
        activos.append(b)
        programar(b)
        empezarActividad(b, estado: st)
        return true
    }

    /// para las capturas: un aviso en la parada 409 con su primer bus, sin pedir permiso de notificaciones
    func demo() async {
        guard let p = try? await API.get("paradas/409", as: Parada.self), let l = (p.lineas ?? []).filter({ $0.min > 2 }).min(by: { $0.min < $1.min }) else { return }
        var a = AvisoActivo(paradaId: p.id, parada: p.nombre, lineaId: l.id, sinoptico: l.sinoptico, estilo: l.estilo ?? "#607d8b",
                            destino: l.nombre, antes: 3, andando: false, llega: Date().addingTimeInterval(Double(l.min) * 60))
        a.minInicial = l.min
        let (st, d) = await estado(a, minutos: l.min)
        a.distInicial = d
        activos = [a]
        empezarActividad(a, estado: st)
    }

    /// los avisos cancelados fuera de la app (Dynamic Island, pantalla bloqueada)
    func aplicarCancelados() {
        let d = UserDefaults.standard
        let ids = Set(d.stringArray(forKey: "avisosCancelados") ?? [])
        guard !ids.isEmpty else { return }
        activos.removeAll { ids.contains($0.id.uuidString) }
        d.removeObject(forKey: "avisosCancelados")
    }
    /// el aviso activo de esa línea en esa parada, si hay
    func activo(parada: Int, linea: Int) -> AvisoActivo? { activos.first { $0.paradaId == parada && $0.lineaId == linea } }

    func quitar(_ a: AvisoActivo) {
        activos.removeAll { $0.id == a.id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [a.id.uuidString])
        terminarActividad(a)
    }

    private func programar(_ a: AvisoActivo) {
        let c = UNMutableNotificationContent()
        let falta = Int((a.llega.timeIntervalSinceNow / 60).rounded())
        c.title = a.andando ? "Sal ya hacia \(a.parada)" : "El \(a.sinoptico) llega en \(max(0, min(falta, a.antes))) min"
        c.body = a.andando ? "El \(a.sinoptico) pasa en unos \(a.antes) min y tardas eso en llegar andando" : "A \(a.parada) · hacia \(a.destino)"
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        c.userInfo = ["url": "buscompostela://parada/\(a.paradaId)"]
        let cuando = max(1, a.llega.addingTimeInterval(-Double(a.antes) * 60).timeIntervalSinceNow)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.id.uuidString, content: c,
                                                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: cuando, repeats: false)))
    }

    /// vuelve a pedir los tiempos de los avisos activos y los reprograma (al abrir la app y en segundo plano)
    func revisar() async {
        aplicarCancelados()
        for a in activos {
            if a.llega < Date().addingTimeInterval(-120) { quitar(a); continue }
            guard let p = try? await API.get("lineas/\(a.lineaId)/parada/\(a.paradaId)", as: Parada.self),
                  let l = p.lineas?.first(where: { $0.id == a.lineaId }) else { continue }
            var n = a
            n.llega = Date().addingTimeInterval(Double(l.min) * 60)
            let faltaba = Int((a.llega.timeIntervalSinceNow / 60).rounded())
            // si el bus ya pasó (estaba llegando y STELA da ya el siguiente, mucho más tarde), el aviso termina
            if faltaba <= 1 && l.min > faltaba + 6 { quitar(a); continue }
            // retraso: llega 3 min o más tarde de lo previsto al crear el aviso; se avisa otra vez solo si empeora 3 min más
            let base = a.llegaInicial ?? a.llega
            let retraso = Int((n.llega.timeIntervalSince(base) / 60).rounded())
            if retraso >= 3 && retraso >= (a.retrasoAvisado ?? 0) + 3 {
                n.retrasoAvisado = retraso
                notificar(id: "retraso-\(a.id.uuidString)", titulo: "El \(a.sinoptico) va con \(retraso) min de retraso",
                          texto: "Ahora llega a \(a.parada) en \(l.min) min, hacia las \(n.llega.hora)", parada: a.paradaId)
            }
            // desvíos u obras nuevas en esa línea mientras esperas
            if let is_ = try? await API.get("incidencias?lang=es", as: [Incidencia].self) {
                let mias = is_.filter { $0.lineas.contains { $0.sinoptico == a.sinoptico } }
                let vistas = Set(a.incidenciasVistas ?? [])
                for i in mias where !vistas.contains(i.id) && a.incidenciasVistas != nil {
                    notificar(id: "incid-\(i.id)-\(a.id.uuidString)", titulo: "Aviso en la \(a.sinoptico)", texto: i.titulo, parada: a.paradaId)
                }
                n.incidenciasVistas = mias.map(\.id)
            }
            if let i = activos.firstIndex(where: { $0.id == a.id }) { activos[i] = n }
            programar(n)
            let (st, _) = await estado(n, minutos: l.min)
            actualizarActividad(n, estado: st)
        }
    }

    private func notificar(id: String, titulo: String, texto: String, parada: Int) {
        let c = UNMutableNotificationContent()
        c.title = titulo; c.body = texto; c.sound = .default
        c.interruptionLevel = .timeSensitive
        c.userInfo = ["url": "buscompostela://parada/\(parada)"]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: actividad en directo

    /// estado de la actividad: minutos, y por dónde va el bus según su GPS (si se puede saber cuál es)
    private func estado(_ a: AvisoActivo, minutos: Int) async -> (LlegadaAttributes.ContentState, Double?) {
        var st = LlegadaAttributes.ContentState(llega: a.llega, avisar: a.llega.addingTimeInterval(-Double(a.antes) * 60), minutos: minutos,
                                                desde: a.desde, conGPS: false, quedan: 0, siguientes: [],
                                                avance: max(0, min(1, 1 - Double(minutos) / Double(max(1, a.minInicial)))), actualizado: Date(),
                                                retraso: max(0, Int((a.llega.timeIntervalSince(a.llegaInicial ?? a.llega) / 60).rounded())))
        guard let loc = try? await Localizar.bus(parada: a.paradaId, linea: a.lineaId), loc.trazado != nil else { return (st, nil) }
        st.conGPS = true
        st.otraVuelta = loc.otraVuelta
        st.enCabecera = loc.enCabecera
        // aún no va hacia tu parada: la distancia sería la de otro recorrido, así que el avance sigue por minutos
        if loc.otraVuelta || loc.enCabecera { return (st, nil) }
        let dist = max(0, loc.paradaS - loc.busS)
        st.quedan = loc.siguientes.count
        st.siguientes = loc.siguientes.prefix(4).map(\.p.nombre)
        if let d0 = a.distInicial, d0 > 0 { st.avance = max(0, min(1, 1 - dist / d0)) }
        return (st, dist)
    }
    private func empezarActividad(_ a: AvisoActivo, estado st: LlegadaAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        terminarActividad(a)
        let attr = LlegadaAttributes(avisoId: a.id.uuidString, paradaId: a.paradaId, lineaId: a.lineaId, parada: a.parada, sinoptico: a.sinoptico, estilo: a.estilo, destino: a.destino)
        _ = try? Activity.request(attributes: attr, content: .init(state: st, staleDate: a.llega.addingTimeInterval(600)))
    }
    private func actualizarActividad(_ a: AvisoActivo, estado st: LlegadaAttributes.ContentState) {
        for act in Activity<LlegadaAttributes>.activities where act.attributes.avisoId == a.id.uuidString {
            Task { await act.update(.init(state: st, staleDate: a.llega.addingTimeInterval(600))) }
        }
    }
    private func terminarActividad(_ a: AvisoActivo) {
        for act in Activity<LlegadaAttributes>.activities where act.attributes.avisoId == a.id.uuidString || (act.attributes.paradaId == a.paradaId && act.attributes.lineaId == a.lineaId) {
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // MARK: avisos semanales

    func crearSemanal(_ s: AvisoSemanal) async -> Bool {
        guard await permiso() else { return false }
        semanales.removeAll { $0.id == s.id }
        semanales.append(s)
        programarSemanal(s)
        return true
    }
    func quitarSemanal(_ s: AvisoSemanal) {
        semanales.removeAll { $0.id == s.id }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: s.dias.map { "\(s.id.uuidString)-\($0)" })
    }
    private func programarSemanal(_ s: AvisoSemanal) {
        for d in s.dias {
            let c = UNMutableNotificationContent()
            c.title = "Tu \(s.sinoptico) en \(s.parada)"
            c.body = "Toca para ver cuándo llega y activar el aviso"
            c.sound = .default
            c.interruptionLevel = .timeSensitive
            c.userInfo = ["url": "buscompostela://parada/\(s.paradaId)"]
            var dc = DateComponents(); dc.weekday = d; dc.hour = s.hora; dc.minute = s.minuto
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(s.id.uuidString)-\(d)", content: c,
                                                                         trigger: UNCalendarNotificationTrigger(dateMatching: dc, repeats: true)))
        }
    }

    // MARK: notificaciones

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let s = r.notification.request.content.userInfo["url"] as? String, let u = URL(string: s) else { return }
        await MainActor.run { self.nav?.abrir(url: u) }
    }
}

// MARK: - Segundo plano: revisar avisos y desvíos de tus líneas

enum Segundo {
    static let id = "app.buscompostela.ios.refresco"
    static func registrar() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { t in
            Task { @MainActor in programar(ajustes: nil) }
            let tarea = Task {
                await Alertas.shared.revisar()
                if UserDefaults.standard.bool(forKey: "desvios") { await revisarDesvios() }
                t.setTaskCompleted(success: true)
            }
            t.expirationHandler = { tarea.cancel() }
        }
    }
    @MainActor static func programar(ajustes: Ajustes?) {
        let hay = !Alertas.shared.activos.isEmpty || UserDefaults.standard.bool(forKey: "desvios")
        guard hay else { return }
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date().addingTimeInterval(Alertas.shared.activos.isEmpty ? 2 * 3600 : 5 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
    /// incidencias nuevas en líneas que pasan por tus favoritas
    static func revisarDesvios() async {
        let d = UserDefaults.standard
        guard let is_ = try? await API.get("incidencias?lang=es", as: [Incidencia].self) else { return }
        let vistas = Set(d.stringArray(forKey: "desviosVistos") ?? [])
        var mias = Set<String>()
        for id in (d.array(forKey: "favIds") as? [Int]) ?? [] {
            if let p = try? await API.get("paradas/\(id)", as: Parada.self) { (p.lineas ?? []).forEach { mias.insert($0.sinoptico) } }
        }
        for i in is_ where !vistas.contains(i.id) && (i.lineas.isEmpty || i.lineas.contains { mias.contains($0.sinoptico) }) {
            let c = UNMutableNotificationContent()
            c.title = i.lineas.isEmpty ? "Aviso de STELA" : "Desvío en " + i.lineas.map(\.sinoptico).joined(separator: ", ")
            c.body = i.titulo
            c.userInfo = ["url": "buscompostela://avisos"]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "desvio-\(i.id)", content: c, trigger: nil))
        }
        d.set(Array(vistas.union(is_.map(\.id))), forKey: "desviosVistos")
    }
}

// MARK: - Hoja "Avisarme"

struct AvisarmeView: View {
    let pedido: PedidoAviso
    @EnvironmentObject var alertas: Alertas
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var ubi: Ubicacion
    @Environment(\.dismiss) var cerrar
    @State private var modo = 0            // 0 = minutos antes, 1 = sal a tiempo, 2 = cada semana
    @State private var antes = 5
    @State private var andando: Int?
    @State private var margen = 2
    @State private var hora = Date()
    @State private var dias: Set<Int> = [2, 3, 4, 5, 6]
    @State private var fallo: String?

    var l: Llegada { pedido.linea }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Chapa(texto: l.sinoptico, estilo: l.estilo)
                        VStack(alignment: .leading) { Text("Hacia " + Texto.destino(l.nombre)).lineLimit(1); Text(pedido.parada.nombre).font(.caption).foregroundStyle(Color.secondary) }
                        Spacer(); Minutos(m: l.min)
                    }
                }
                if let ya = alertas.activo(parada: pedido.parada.id, linea: l.id) {
                    Section {
                        Label(ya.andando ? "Ya tienes un aviso para salir a tiempo" : "Ya tienes un aviso \(ya.antes) min antes", systemImage: "bell.badge.fill")
                        Button("Cancelar ese aviso", role: .destructive) { alertas.quitar(ya); cerrar() }
                    } footer: { Text("Si activas otro, sustituye a este") }
                }
                Picker("Tipo", selection: $modo) {
                    Text("Minutos antes").tag(0); Text("Sal a tiempo").tag(1); Text("Cada semana").tag(2)
                }
                .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())

                switch modo {
                case 0:
                    Section {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                            ForEach([1, 2, 3, 5, 7, 10, 12, 15], id: \.self) { m in
                                Button { antes = m } label: {
                                    VStack(spacing: 0) { Text("\(m)").font(.title3.weight(.semibold)).monospacedDigit(); Text("min").font(.caption2) }
                                        .frame(maxWidth: .infinity, minHeight: 52)
                                        .background(antes == m ? AnyShapeStyle(Color.stela) : AnyShapeStyle(Color(.tertiarySystemFill)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .foregroundStyle(antes == m ? .white : .primary)
                                        .opacity(m >= l.min ? 0.45 : 1)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } footer: {
                        Text(antes >= l.min ? "El bus llega antes: te avisaré ya" : "Te avisaré cuando el \(l.sinoptico) esté a \(antes) min, hacia las \(Date().addingTimeInterval(Double(l.min - antes) * 60).hora)")
                    }
                case 1:
                    Section {
                        if let a = andando {
                            Label("\(a) min andando hasta la parada", systemImage: "figure.walk")
                            Stepper("Margen: \(margen) min", value: $margen, in: 0...10)
                        } else if ubi.coord == nil { Button("Usar mi ubicación") { ubi.pedir() } }
                        else { HStack { ProgressView(); Text("Calculando…").foregroundStyle(Color.secondary) } }
                    } footer: {
                        if let a = andando { Text(a + margen >= l.min ? "Ya es hora de salir" : "Te avisaré para salir cuando el bus esté a \(a + margen) min (\(a) andando + \(margen) de margen)") }
                    }
                default:
                    Section {
                        DatePicker("Hora", selection: $hora, displayedComponents: .hourAndMinute)
                        HStack {
                            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { d in
                                let n = ["", "D", "L", "M", "X", "J", "V", "S"][d]
                                Button { if dias.contains(d) { dias.remove(d) } else { dias.insert(d) } } label: {
                                    Text(n).font(.subheadline.weight(.semibold)).frame(width: 36, height: 36)
                                        .background(dias.contains(d) ? AnyShapeStyle(Color.stela) : AnyShapeStyle(Color(.tertiarySystemFill)), in: Circle())
                                        .foregroundStyle(dias.contains(d) ? .white : .primary)
                                }
                                .buttonStyle(.plain).frame(maxWidth: .infinity)
                            }
                        }
                    } footer: { Text(dias.isEmpty ? "Elige al menos un día" : "A esa hora te recordaré mirar el \(l.sinoptico) en \(pedido.parada.nombre). Al tocar el aviso se abre la parada") }
                }
                if let fallo { Text(fallo).foregroundStyle(.red).font(.footnote) }
            }
            .navigationTitle("Avisarme").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { cerrar() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Activar") { Task { await activar() } }.disabled((modo == 1 && andando == nil) || (modo == 2 && dias.isEmpty))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { antes = ajustes.avisoMin }
        .task(id: modo) {
            guard modo == 1, andando == nil else { return }
            if ubi.coord == nil { ubi.pedir() }
            andando = await minutosAndando()
        }
    }

    func minutosAndando() async -> Int? {
        guard let c = ubi.coord else { return nil }
        let r = MKDirections.Request()
        r.source = MKMapItem(placemark: MKPlacemark(coordinate: c))
        r.destination = MKMapItem(placemark: MKPlacemark(coordinate: pedido.parada.coordenadas.cl))
        r.transportType = .walking
        guard let t = try? await MKDirections(request: r).calculateETA() else { return nil }
        return Int((t.expectedTravelTime / 60).rounded(.up))
    }

    func activar() async {
        var ok = false
        switch modo {
        case 0: ok = await alertas.crear(pedido, antes: antes, andando: false)
        case 1: ok = await alertas.crear(pedido, antes: (andando ?? 0) + margen, andando: true)
        default:
            let c = Calendar.current.dateComponents([.hour, .minute], from: hora)
            ok = await alertas.crearSemanal(AvisoSemanal(paradaId: pedido.parada.id, parada: pedido.parada.nombre, lineaId: l.id, sinoptico: l.sinoptico,
                                                         estilo: l.estilo ?? "#607d8b", hora: c.hour ?? 8, minuto: c.minute ?? 0, dias: Array(dias)))
        }
        if ok { UINotificationFeedbackGenerator().notificationOccurred(.success); cerrar() }
        else { fallo = "Activa las notificaciones de Bus Compostela en Ajustes del iPhone" }
    }
}
