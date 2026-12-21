import SwiftUI

// MARK: - Favoritas

struct FavoritasView: View {
    @EnvironmentObject var favs: Favoritas
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var red: Red
    @State private var paradas: [Int: Parada] = [:]
    @State private var hora: String?
    @State private var renombrando: Favorita?
    @State private var alias = ""
    @State private var buscar = ""

    var body: some View {
        List {
            Section { MisSitiosFila() }
            Group {
                if favs.lista.isEmpty && cercanas.isEmpty {
                    Vacio(titulo: "Sin favoritas", icono: "star", texto: "Abre una parada y pulsa la estrella para tener aquí sus próximos buses")
                    Section { Button { nav.pestana = .buscar } label: { Label("Paradas cerca de mí", systemImage: "location") } }
                }
                // sin favoritas pero sabiendo dónde estás: las dos paradas más cercanas, hasta que guardes las tuyas
                if favs.lista.isEmpty && !cercanas.isEmpty {
                    ForEach(cercanas) { p in seccion(id: p.id, titulo: p.nombre, fav: nil) }
                    Section { } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            EnDirecto(hora: hora)
                            Text("Las paradas más cercanas a ti. Pulsa la estrella para guardar una en Favoritas")
                        }
                    }
                }
                ForEach(favs.lista) { f in seccion(id: f.id, titulo: f.titulo, fav: f) }
                if !favs.lista.isEmpty {
                    Section { } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            EnDirecto(hora: hora)
                            Text("Mantén pulsado el nombre de una parada para renombrarla o quitarla. El orden se cambia en Editar")
                        }
                    }
                }
            }
        }
        .navigationTitle("Favoritas")
        .toolbar {
            if !favs.lista.isEmpty { ToolbarItem(placement: .topBarLeading) { NavigationLink("Editar") { OrdenFavoritas() } } }
        }
        .barraComun()
        .refreshable { await cargar() }
        .task(id: favs.lista.map(\.id) + cercanas.map(\.id)) {
            await cargar()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(ajustes.refresco)); await cargar() }
        }
        .alert("Nombre de la parada", isPresented: Binding(get: { renombrando != nil }, set: { if !$0 { renombrando = nil } })) {
            TextField(renombrando?.nombre ?? "", text: $alias)
            Button("Guardar") { if let f = renombrando { favs.renombrar(f.id, alias) } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("Por ejemplo, «Casa» o «Trabajo». Déjalo vacío para usar el de STELA") }
    }

    /// las dos paradas más cercanas (solo si no tienes favoritas)
    var cercanas: [ParadaCorta] {
        guard favs.lista.isEmpty, let c = ubi.coord else { return [] }
        return Array(red.paradas.map { ($0, Planificador.metros(c, $0.coordenadas.cl)) }
            .filter { $0.1 < 600 }.sorted { $0.1 < $1.1 }.prefix(2).map(\.0))
    }

    @ViewBuilder func seccion(id: Int, titulo: String, fav: Favorita?) -> some View {
        Section {
            if let p = paradas[id] {
                let ls = (p.lineas ?? []).sorted { $0.min < $1.min }
                // igual que en la parada: tocar un bus abre "Ver dónde va"
                ForEach(ls.prefix(ajustes.simple ? 3 : (fav == nil ? 3 : 4))) { l in
                    Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: { FilaLlegada(l: l).foregroundStyle(Color.primary) }
                }
                if ls.isEmpty { Text("Sin buses próximos").foregroundStyle(Color.secondary) }
            } else { HStack { ProgressView(); Text("Cargando…").foregroundStyle(Color.secondary) } }
        } header: {
            HStack(spacing: 6) {
                Button { nav.ir(.parada(id)) } label: {
                    HStack(spacing: 6) {
                        Text(titulo).font(.headline).foregroundStyle(Color.primary).lineLimit(1)
                        Text("\(id)").font(.caption).monospacedDigit().foregroundStyle(Color.secondary)
                        Spacer()
                        if fav != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel)) }
                    }
                }
                if fav == nil {
                    Button { favs.alternar(id, nombre: titulo) } label: {
                        Image(systemName: "star").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
                    }
                    .accessibilityLabel("Añadir \(titulo) a favoritas")
                }
            }
            .textCase(nil)
            .contextMenu {
                if let f = fav {
                    Button { alias = f.alias ?? ""; renombrando = f } label: { Label("Cambiar nombre", systemImage: "pencil") }
                    Button { nav.verEnMapa(parada: f.id) } label: { Label("Ver en el mapa", systemImage: "map") }
                    Button(role: .destructive) { favs.alternar(f.id, nombre: f.nombre) } label: { Label("Quitar de favoritas", systemImage: "star.slash") }
                }
            }
        }
    }

    func cargar() async {
        let ids = favs.lista.map(\.id) + cercanas.map(\.id)
        await withTaskGroup(of: (Int, Parada?).self) { g in
            for id in ids { g.addTask { (id, try? await API.get("paradas/\(id)", as: Parada.self)) } }
            for await (id, p) in g {
                guard let p else { continue }
                withAnimation { paradas[id] = p }
                if favs.lista.contains(where: { $0.id == id }) { favs.actualizarNombre(id, p.nombre) }
                hora = p.actualizado
            }
        }
    }
}

struct OrdenFavoritas: View {
    @EnvironmentObject var favs: Favoritas
    var body: some View {
        List {
            ForEach(favs.lista) { f in
                VStack(alignment: .leading) { Text(f.titulo); Text("Parada \(f.id)").font(.caption).foregroundStyle(Color.secondary) }
            }
            .onMove { favs.lista.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { favs.lista.remove(atOffsets: $0) }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Ordenar favoritas").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Buscar (la pestaña con la lupa): paradas por nombre o número, y líneas

struct BuscarView: View {
    @EnvironmentObject var ubi: Ubicacion
    @State private var cerca: [ParadaCorta]?
    @EnvironmentObject var red: Red
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var favs: Favoritas
    @State private var texto = ""
    @AppStorage("buscadas") private var buscadasData = Data()
    var buscadas: [ParadaCorta] { (try? JSONDecoder().decode([ParadaCorta].self, from: buscadasData)) ?? [] }

    var body: some View {
        List {
            Section {
                NavigationLink(value: Destino.planificar(nil)) {
                    Label { VStack(alignment: .leading, spacing: 2) { Text("Cómo ir a un sitio"); Text("Dirección, lugar o parada · en bus y andando").font(.caption).foregroundStyle(Color.secondary) } }
                          icon: { Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").foregroundStyle(Color.stela) }
                }
            }
            if texto.trimmingCharacters(in: .whitespaces).isEmpty {
                // sin texto: las paradas que tienes cerca (como Apple Maps al abrir la búsqueda)
                Section {
                    if let cerca {
                        ForEach(cerca) { p in NavigationLink(value: Destino.parada(p.id)) { FilaParada(p: p) } }
                    } else if ubi.coord == nil {
                        Button { ubi.pedir() } label: { Label(ubi.denegada ? "Activa la ubicación en Ajustes del iPhone" : "Usar mi ubicación", systemImage: "location") }
                    } else { HStack { ProgressView(); Text("Buscando paradas cerca…").foregroundStyle(Color.secondary) } }
                } header: { Text("Cerca de ti") }
                if !buscadas.isEmpty {
                    Section("Recientes") {
                        ForEach(buscadas) { p in NavigationLink(value: Destino.parada(p.id)) { FilaParada(p: p) } }
                    }
                }
                Section {
                    Label("Escribe el nombre de una parada, de una calle o su número. También puedes buscar líneas, como «L5» o «Hospital»", systemImage: "magnifyingglass")
                        .font(.subheadline).foregroundStyle(Color.secondary)
                }
            } else {
                Buscador(texto: texto) { p in recordar(p) }
            }
        }
        .navigationTitle("Buscar")
        .searchable(text: $texto, prompt: "Parada, calle, número o línea")
        .barraComun()
        .task { await red.cargar() }
        .task(id: ubi.coord.map { "\(Int($0.latitude * 3000)),\(Int($0.longitude * 3000))" }) {
            guard let c = ubi.coord else { ubi.pedir(); return }
            cerca = (try? await API.get("cerca?lat=\(c.latitude)&lon=\(c.longitude)", as: [ParadaCorta].self)).map { Array($0.prefix(8)) } ?? []
        }
    }
    func recordar(_ p: ParadaCorta) {
        var l = buscadas.filter { $0.id != p.id }
        l.insert(p, at: 0)
        buscadasData = (try? JSONEncoder().encode(Array(l.prefix(8)))) ?? Data()
    }
}

// MARK: - Resultados de búsqueda

struct Buscador: View {
    let texto: String
    var elegida: (ParadaCorta) -> Void = { _ in }
    @EnvironmentObject var red: Red
    @EnvironmentObject var nav: Navegacion
    @State private var paradas: [ParadaCorta] = []
    @State private var sitios: [Lugar] = []

    var body: some View {
        let t = texto.trimmingCharacters(in: .whitespaces)
        let lineas = red.lineas.filter { $0.sinoptico.localizedCaseInsensitiveCompare(t) == .orderedSame || $0.sinoptico.lowercased().hasPrefix(t.lowercased()) || $0.nombre.localizedCaseInsensitiveContains(t) }
        if let n = Int(t) {
            Section { Button { nav.ir(.parada(n)) } label: { Label("Abrir la parada \(n)", systemImage: "number") } }
        }
        if !lineas.isEmpty {
            Section("Líneas") {
                ForEach(lineas.prefix(6)) { l in
                    Button { nav.ir(.linea(l)) } label: {
                        HStack(spacing: 12) { Chapa(texto: l.sinoptico, estilo: l.estilo); Text(l.nombre).foregroundStyle(Color.primary).lineLimit(2) }
                    }
                }
            }
        }
        Section("Paradas") {
            ForEach(paradas) { p in Button { elegida(p); nav.ir(.parada(p.id)) } label: { FilaParada(p: p).foregroundStyle(Color.primary) } }
            if paradas.isEmpty && t.count >= 2 && sitios.isEmpty { Text("Sin paradas con «\(t)»").foregroundStyle(Color.secondary) }
        }
        .task(id: t) {
            guard t.count >= 2 else { paradas = []; sitios = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            // primero las que ya tenemos guardadas (al momento), luego el Worker
            // por nombre: todas las palabras, sin tildes ni mayúsculas ("praza galicia", "rosalia"); o por número
            let simple = { (s: String) in s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "es")) }
            let palabras = simple(t).split(separator: " ").map(String.init)
            let local = red.paradas.filter { p in
                let n = simple(p.nombre)
                return String(p.id) == t || palabras.allSatisfy { n.contains($0) }
            }.sorted { a, b in
                let an = simple(a.nombre).hasPrefix(palabras.first ?? ""), bn = simple(b.nombre).hasPrefix(palabras.first ?? "")
                return an != bn ? an : a.nombre < b.nombre
            }
            paradas = Array(local.prefix(60))
            if local.isEmpty, let r = try? await API.get("paradas/buscar?q=\(API.q(t))", as: [ParadaCorta].self) { paradas = r }
            // calles, plazas y sitios de Santiago (buscador de STELA)
            let r = await SitioSTELA.buscar(t)
            if !Task.isCancelled { sitios = r }
        }
        if !sitios.isEmpty {
            Section {
                ForEach(sitios, id: \.self) { l in
                    Button { nav.ir(.planificar(l)) } label: {
                        Label { VStack(alignment: .leading) { Text(l.nombre).foregroundStyle(Color.primary); Text(l.detalle).font(.caption).foregroundStyle(Color.secondary) } }
                              icon: { Image(systemName: "mappin.circle.fill").foregroundStyle(Color.stela) }
                    }
                }
            } header: { Text("Sitios") } footer: { Text("Toca un sitio para ver cómo ir en bus") }
        }
    }
}

// MARK: - Cerca

struct CercaView: View {
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var nav: Navegacion
    @State private var paradas: [ParadaCorta]?
    @State private var error: String?
    @State private var buscar = ""

    var body: some View {
        List {
            if ubi.coord == nil {
                ContentUnavailableView {
                    Label(ubi.denegada ? "Sin permiso de ubicación" : "¿Dónde estás?", systemImage: "location.circle")
                } description: {
                    Text(ubi.denegada ? "Actívalo en Ajustes del iPhone › Bus Compostela › Ubicación" : "Deja que la app vea tu ubicación para enseñarte las paradas más cercanas")
                } actions: {
                    if ubi.denegada { Button("Abrir Ajustes") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) } }
                    else { Button("Usar mi ubicación") { ubi.pedir() }.buttonStyle(.borderedProminent) }
                }
            } else if let error {
                Vacio(titulo: "No se pudo cargar", icono: "wifi.exclamationmark", texto: error)
            } else if let paradas {
                if !UserDefaults.standard.bool(forKey: "simple") {
                    Section { Button { nav.verEnMapa() } label: { Label("Ver en el mapa", systemImage: "map") } }
                }
                Section("Cerca de ti") {
                    ForEach(paradas) { p in NavigationLink(value: Destino.parada(p.id)) { FilaParada(p: p) } }
                }
            } else { Cargando() }
        }
        .navigationTitle("Cerca")
        .barraComun()
        .refreshable { ubi.pedir(); await cargar() }
        .task(id: ubi.coord.map { "\(Int($0.latitude * 3000)),\(Int($0.longitude * 3000))" }) {
            if ubi.coord == nil { ubi.pedir() } else { await cargar() }
        }
    }
    func cargar() async {
        guard let c = ubi.coord else { return }
        do { paradas = Array(try await API.get("cerca?lat=\(c.latitude)&lon=\(c.longitude)", as: [ParadaCorta].self).prefix(20)); error = nil }
        catch API.Fallo.servidor(400) { error = "Estás fuera de Santiago de Compostela" }
        catch { self.error = error.localizedDescription }
    }
}
