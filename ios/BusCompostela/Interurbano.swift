import SwiftUI

// MARK: - Interurbano: autobuses de la Xunta entre concellos de Galicia

struct ViajeGuardado: Codable, Hashable { let o: LugarX; let d: LugarX }

struct InterurbanoView: View {
    @EnvironmentObject var nav: Navegacion
    @AppStorage("xOrigen") private var oData = Data()
    @AppStorage("xDestino") private var dData = Data()
    @AppStorage("xRecientes") private var recData = Data()
    @State private var origen: LugarX?
    @State private var destino: LugarX?
    @State private var dia = 0
    @State private var editando: Int?     // 0 = origen, 1 = destino

    var recientes: [ViajeGuardado] { (try? JSONDecoder().decode([ViajeGuardado].self, from: recData)) ?? [] }

    var body: some View {
        List {
            Section {
                campo("Desde (concello o parada)", origen, icono: "circle.circle") { editando = 0 }
                campo("Hasta (concello o parada)", destino, icono: "mappin.circle.fill") { editando = 1 }
                Button { (origen, destino) = (destino, origen) } label: { Label("Intercambiar", systemImage: "arrow.up.arrow.down") }
                    .disabled(origen == nil && destino == nil)
            }
            Section {
                Picker("Día", selection: $dia) {
                    Text("Hoy").tag(0); Text("Mañana").tag(1)
                    Text(Date().addingTimeInterval(2 * 86400).formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "es_ES"))).capitalized).tag(2)
                }
                .pickerStyle(.segmented)
                Button { buscar() } label: { Label("Buscar buses", systemImage: "magnifyingglass").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.indigo).controlSize(.large)
                    .disabled(origen == nil || destino == nil)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if !recientes.isEmpty {
                Section("Búsquedas recientes") {
                    ForEach(recientes, id: \.self) { r in
                        Button { origen = r.o; destino = r.d; buscar() } label: {
                            Label("\(r.o.bonito) → \(r.d.bonito)", systemImage: "clock.arrow.circlepath").foregroundStyle(Color.primary)
                        }
                    }
                }
            }
            if let o = origen, !o.esConcello {
                Section { Button { nav.ir(.salidasX(o)) } label: { Label("Salidas desde \(o.bonito)", systemImage: "list.bullet.clipboard") } }
            }
        }
        .navigationTitle("Interurbano")
        .onAppear {
            origen = try? JSONDecoder().decode(LugarX.self, from: oData)
            destino = try? JSONDecoder().decode(LugarX.self, from: dData)
        }
        .onChange(of: origen) { _, v in oData = (try? JSONEncoder().encode(v)) ?? Data() }
        .onChange(of: destino) { _, v in dData = (try? JSONEncoder().encode(v)) ?? Data() }
        .sheet(item: Binding(get: { editando.map { Campo(id: $0) } }, set: { editando = $0?.id })) { c in
            BuscarLugar(titulo: c.id == 0 ? "Desde" : "Hasta") { l in if c.id == 0 { origen = l } else { destino = l }; editando = nil }
        }
    }

    struct Campo: Identifiable { let id: Int }

    func campo(_ t: String, _ l: LugarX?, icono: String, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            HStack(spacing: 12) {
                Image(systemName: icono).foregroundStyle(.indigo).frame(width: 24)
                if let l {
                    VStack(alignment: .leading) {
                        Text(l.bonito).foregroundStyle(Color.primary)
                        Text(l.esConcello ? "Concello" : l.concello).font(.caption).foregroundStyle(.secondary)
                    }
                } else { Text(t).foregroundStyle(.secondary) }
                Spacer()
            }
        }
    }

    func buscar() {
        guard let o = origen, let d = destino else { return }
        var r = recientes.filter { !($0.o == o && $0.d == d) }
        r.insert(ViajeGuardado(o: o, d: d), at: 0)
        recData = (try? JSONEncoder().encode(Array(r.prefix(6)))) ?? Data()
        nav.ir(.viajesX(o, d, Calendar.current.date(byAdding: .day, value: dia, to: Date()) ?? Date()))
    }
}

struct BuscarLugar: View {
    let titulo: String
    let elegido: (LugarX) -> Void
    @Environment(\.dismiss) var cerrar
    @State private var texto = ""
    @State private var res: [LugarX] = []
    @State private var buscando = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(res) { l in
                    Button { elegido(l) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: l.esConcello ? "building.2" : "signpost.right").foregroundStyle(.indigo).frame(width: 24)
                            VStack(alignment: .leading) {
                                Text(l.bonito).foregroundStyle(Color.primary)
                                Text(l.esConcello ? "Concello · todas sus paradas" : l.concello).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if res.isEmpty && texto.count >= 3 && !buscando { Text("Sin resultados para «\(texto)»").foregroundStyle(.secondary) }
            }
            .overlay { if buscando { ProgressView() } }
            .searchable(text: $texto, placement: .navigationBarDrawer(displayMode: .always), prompt: "Concello o parada")
            .navigationTitle(titulo).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { cerrar() } } }
            .task(id: texto) {
                guard texto.count >= 3 else { res = []; return }
                try? await Task.sleep(for: .milliseconds(300))
                buscando = true; defer { buscando = false }
                res = (try? await API.get("buscar?q=\(API.q(texto))", base: API.xunta, as: [LugarX].self)) ?? []
            }
        }
    }
}

struct ViajesXView: View {
    let origen: LugarX, destino: LugarX, fecha: Date
    @State private var viajes: [ViajeX]?
    @State private var error: String?

    var body: some View {
        List {
            if let viajes {
                if viajes.isEmpty { Vacio(titulo: "Sin buses", icono: "bus", texto: "No hay autobuses de la Xunta entre estos dos lugares ese día") }
                ForEach(viajes) { v in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(v.sale).font(.title3.weight(.semibold)).monospacedDigit()
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            Text(v.llega).font(.title3).monospacedDigit()
                            Spacer()
                            Text(Texto.duracion(v.sale, v.llega)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("\(Texto.lugar(v.desde)) → \(Texto.lugar(v.hasta))").font(.subheadline)
                        Text([v.linea, v.operador].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            if let f = v.frecuencia { etiqueta(f, .secondary) }
                            if v.demanda == true { etiqueta("Bajo demanda", .orange) }
                            if v.escolar == true { etiqueta("Transporte escolar", .blue) }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else if let error { Vacio(titulo: "No se pudo cargar", icono: "wifi.exclamationmark", texto: error) }
            else { Cargando() }
        }
        .navigationTitle("\(origen.bonito) → \(destino.bonito)")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            Text(fecha.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "es_ES")))).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
        }
        .task {
            let f = fecha.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
            do { viajes = try await API.get("viajes?o=\(origen.id)&ot=\(origen.tipo)&d=\(destino.id)&dt=\(destino.tipo)&fecha=\(f)", base: API.xunta, as: [ViajeX].self) }
            catch { self.error = "El servidor de la Xunta no responde ahora mismo" }
        }
    }
    func etiqueta(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption2.weight(.semibold)).foregroundStyle(c).padding(.horizontal, 6).padding(.vertical, 2).background(c.opacity(0.12), in: Capsule())
    }
}

struct SalidasXView: View {
    let parada: LugarX
    @State private var datos: SalidasX?
    @State private var error: String?
    var body: some View {
        List {
            if let d = datos {
                if d.resultados.isEmpty { Vacio(titulo: "Sin salidas", icono: "bus", texto: "No salen más autobuses hoy desde esta parada") }
                ForEach(d.resultados, id: \.self) { s in
                    HStack(alignment: .top, spacing: 12) {
                        Text(s.hora).font(.headline).monospacedDigit().frame(width: 56, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hacia \(s.destino)").lineLimit(2)
                            Text([s.linea, s.llega.map { "llega \($0)" }].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let error { Vacio(titulo: "No se pudo cargar", icono: "wifi.exclamationmark", texto: error) }
            else { Cargando() }
        }
        .navigationTitle(parada.bonito)
        .task {
            let ahora = Date()
            let f = ahora.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
            let k = Calendar.current.dateComponents([.hour, .minute], from: ahora)
            let h = String(format: "%02d:%02d", k.hour ?? 0, k.minute ?? 0)
            do { datos = try await API.get("salidas?parada=\(parada.id)&fecha=\(f)&desde=\(API.q(h))", base: API.xunta, as: SalidasX.self) }
            catch { self.error = "El servidor de la Xunta no responde ahora mismo" }
        }
    }
}
