import SwiftUI
import MapKit

struct LineasView: View {
    @EnvironmentObject var red: Red
    @EnvironmentObject var nav: Navegacion
    @State private var buscar = ""

    var body: some View {
        List {
            if !buscar.isEmpty { Buscador(texto: buscar) }
            else {
                Section {
                    NavigationLink(value: Destino.interurbano) {
                        HStack(spacing: 12) {
                            Image(systemName: "bus.doubledecker.fill").font(.title3).foregroundStyle(.white)
                                .frame(width: 40, height: 40).background(Color.indigo, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading) {
                                Text("Autobuses interurbanos").font(.headline)
                                Text("Entre concellos de toda Galicia · Xunta").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                ForEach(TipoLinea.allCases, id: \.self) { tipo in
                    let ls = red.lineas.filter { $0.tipo == tipo }
                    if !ls.isEmpty {
                        Section {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                                ForEach(ls) { l in
                                    Button { nav.ir(.linea(l)) } label: {
                                        Text(l.sinoptico).font(.headline).foregroundStyle(l.tinta)
                                            .lineLimit(1).fixedSize()
                                            .frame(maxWidth: .infinity).frame(height: 56)
                                            .background(l.color, in: tipo.forma)
                                            .overlay(alignment: .topTrailing) {
                                                if (l.incidencias ?? 0) > 0 { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).background(Circle().fill(.background)).offset(x: 4, y: -4) }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Línea \(l.sinoptico), \(l.nombre)")
                                }
                            }
                            .padding(.vertical, 6)
                        } header: {
                            HStack(alignment: .firstTextBaseline) { Text(tipo.rawValue); Text(tipo.detalle).foregroundStyle(.secondary).textCase(nil).font(.caption) }
                        }
                    }
                }
                Section("Todas las líneas") {
                    ForEach(red.lineas) { l in
                        NavigationLink(value: Destino.linea(l)) {
                            HStack(spacing: 12) { Chapa(texto: l.sinoptico, estilo: l.estilo); Text(l.nombre).lineLimit(2) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Líneas")
        .searchable(text: $buscar, prompt: "Parada, número o línea")
        .barraComun()
        .overlay { if red.lineas.isEmpty { ProgressView() } }
        .refreshable { await red.cargar(forzar: true) }
        .task { await red.cargar() }
    }
}

func rectDe(_ cs: [CLLocationCoordinate2D]) -> MKMapRect {
    let r = cs.map { MKMapPoint($0) }.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 1, height: 1))) }
    return r.insetBy(dx: -r.width * 0.12, dy: -r.height * 0.12)
}

struct LineaView: View {
    let linea: Linea
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ajustes: Ajustes
    @State private var trayectos: [Trayecto] = []
    @State private var sel: Int?
    @State private var paradas: [ParadaCorta] = []
    @State private var ruta: [CLLocationCoordinate2D] = []
    @State private var info: DetalleLinea?
    @State private var incid: [Incidencia] = []

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Chapa(texto: linea.sinoptico, estilo: linea.estilo, grande: true)
                    VStack(alignment: .leading) {
                        Text("Línea \(linea.sinoptico)").font(.subheadline).foregroundStyle(.secondary)
                        Text(linea.nombre).font(.title3.weight(.semibold))
                    }
                }
                Map(position: .constant(ruta.count > 1 ? .rect(rectDe(ruta)) : .automatic), interactionModes: []) {
                    if ruta.count > 1 { MapPolyline(coordinates: ruta).stroke(linea.color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)) }
                    if let a = ruta.first { Annotation("Salida", coordinate: a) { Circle().fill(.white).stroke(linea.color, lineWidth: 4).frame(width: 14, height: 14) } }
                }
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture { nav.verEnMapa(linea: linea.id) }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                HStack(spacing: 8) {
                    Button { nav.verEnMapa(linea: linea.id) } label: { Label("Mapa", systemImage: "map").frame(maxWidth: .infinity) }
                    if let w = info?.web ?? linea.web, let u = URL(string: w) {
                        Link(destination: u) { Label("Horarios", systemImage: "clock").frame(maxWidth: .infinity) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
            if !incid.isEmpty {
                Section("Avisos en esta línea") {
                    ForEach(incid) { i in Label(i.titulo, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }
            }
            if trayectos.count > 1 {
                Section("Sentido") {
                    Picker("Recorrido", selection: $sel) { ForEach(trayectos) { Text($0.nombre).tag(Optional($0.id)) } }
                        .pickerStyle(.inline).labelsHidden()
                }
            }
            Section("Recorrido · \(paradas.count) paradas") {
                ForEach(Array(paradas.enumerated()), id: \.offset) { i, p in
                    NavigationLink(value: Destino.parada(p.id)) {
                        HStack(spacing: 14) {
                            ZStack {
                                Rectangle().fill(linea.color).frame(width: 4)
                                    .padding(.top, i == 0 ? 24 : -14).padding(.bottom, i == paradas.count - 1 ? 24 : -14)
                                Circle().fill(Color(.secondarySystemGroupedBackground)).stroke(linea.color, lineWidth: 3)
                                    .frame(width: i == 0 || i == paradas.count - 1 ? 16 : 12)
                            }
                            .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.nombre).lineLimit(2)
                                Text(i == 0 ? "Sale de aquí · parada \(p.id)" : "Parada \(p.id)" + ((p.minuto ?? 0) > 0 ? " · \(p.minuto!) min desde la salida" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                                let otras = (p.lineas ?? []).filter { $0.sinoptico != linea.sinoptico }
                                if !otras.isEmpty {
                                    HStack(spacing: 3) {
                                        ForEach(otras.prefix(6), id: \.sinoptico) { o in
                                            Text(o.sinoptico).font(.caption2.weight(.bold)).foregroundStyle(Color.sobre(o.estilo))
                                                .padding(.horizontal, 4).background(Color(hex: o.estilo ?? "#607d8b"), in: RoundedRectangle(cornerRadius: 4))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if let i = info?.informacion, !i.isEmpty {
                Section("Información") {
                    Text(i.replacingOccurrences(of: "</p>", with: "\n").replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(linea.sinoptico)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            trayectos = (try? await API.get("lineas/\(linea.id)/trayectos", as: [Trayecto].self)) ?? []
            if sel == nil { sel = trayectos.first?.id }
            info = try? await API.get("lineas/\(linea.id)?lang=\(ajustes.idioma.rawValue)", as: DetalleLinea.self)
            let inc = (try? await API.get("incidencias?lang=\(ajustes.idioma.rawValue)", as: [Incidencia].self)) ?? []
            incid = inc.filter { $0.lineas.contains { $0.sinoptico == linea.sinoptico } }
        }
        .task(id: sel) {
            guard let t = sel else { return }
            paradas = (try? await API.get("trayectos/\(t)/paradas", as: [ParadaCorta].self)) ?? []
            let r = try? await API.get("trayectos/\(t)/recorrido", as: Recorrido.self)
            ruta = r?.coordinates.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil } ?? []
        }
    }
}
