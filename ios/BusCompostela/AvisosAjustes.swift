import SwiftUI

// MARK: - Avisos: incidencias de STELA y tus avisos

struct AvisosView: View {
    @Binding var activos: Int
    @EnvironmentObject var alertas: Alertas
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var nav: Navegacion
    @State private var incid: [Incidencia]?

    var body: some View {
        List {
            if !alertas.activos.isEmpty {
                Section("Avisos activos") {
                    ForEach(alertas.activos) { a in
                        // dos botones separados (antes "Cancelar" iba dentro de la fila-botón y a veces abría la parada)
                        HStack(spacing: 12) {
                            Button { nav.ir(.dondeVa(parada: a.paradaId, linea: a.lineaId)) } label: {
                                HStack(spacing: 12) {
                                    Chapa(texto: a.sinoptico, estilo: a.estilo)
                                    VStack(alignment: .leading) {
                                        Text(a.parada).lineLimit(1).foregroundStyle(Color.primary)
                                        Text(a.andando ? "Te dirá cuándo salir" : "Suena \(a.antes) min antes").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    Text(a.llega, style: .timer).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Color.primary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button("Cancelar", role: .destructive) { withAnimation { alertas.quitar(a) } }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    .onDelete { i in i.map { alertas.activos[$0] }.forEach(alertas.quitar) }
                }
            }
            Section {
                if alertas.semanales.isEmpty {
                    Label { Text("En una parada, desliza una línea a la izquierda (o mantenla pulsada) › **Avisarme** › **Cada semana**: te recordará tu bus los días y a la hora que digas") } icon: { Image(systemName: "lightbulb") }
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(alertas.semanales) { s in
                    HStack(spacing: 12) {
                        Chapa(texto: s.sinoptico, estilo: s.estilo)
                        VStack(alignment: .leading) { Text(s.parada).lineLimit(1); Text(s.texto).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                        Spacer()
                        Button("Quitar", role: .destructive) { withAnimation { alertas.quitarSemanal(s) } }
                            .buttonStyle(.bordered).controlSize(.mini)
                    }
                }
                .onDelete { i in i.map { alertas.semanales[$0] }.forEach(alertas.quitarSemanal) }
            } header: { Text("Tus avisos programados") }

            Section {
                if let incid {
                    if incid.isEmpty {
                        Label("Sin incidencias: todas las líneas funcionan con normalidad", systemImage: "checkmark.seal").foregroundStyle(.secondary)
                    }
                    ForEach(incid) { i in
                        DisclosureGroup {
                            if let t = i.textoPlano, !t.isEmpty { Text(t).font(.subheadline) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(i.titulo).font(.subheadline.weight(.semibold))
                                if !i.lineas.isEmpty {
                                    HStack(spacing: 4) { ForEach(i.lineas, id: \.sinoptico) { Chapa(texto: $0.sinoptico, estilo: $0.estilo).scaleEffect(0.85) } }
                                }
                            }
                        }
                    }
                } else { Cargando() }
            } header: { Text("Incidencias de STELA") }
        }
        .navigationTitle("Avisos")
        .barraComun()
        .refreshable { await cargar() }
        .task { await cargar() }
    }
    func cargar() async {
        incid = (try? await API.get("incidencias?lang=\(ajustes.idioma.rawValue)", as: [Incidencia].self)) ?? []
        activos = incid?.count ?? 0
    }
}

// MARK: - Ajustes

struct AjustesView: View {
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var red: Red
    @EnvironmentObject var favs: Favoritas
    @State private var borrado = false
    @State private var confirmar = false
    @State private var verTarifas = false

    var body: some View {
        Form {
            Section {
                Button { verTarifas = true } label: { Label("Billetes, bonos y recargas", systemImage: "creditcard") }
            }
            Section("Apariencia") {
                Toggle(isOn: $ajustes.simple) {
                    Label { VStack(alignment: .leading) { Text("Modo simple"); Text("Letra más grande, sin animaciones y solo lo básico: tus paradas, líneas y avisos").font(.caption).foregroundStyle(.secondary) } }
                          icon: { Image(systemName: "figure.stand") }
                }
                Picker(selection: $ajustes.tema) { ForEach(Tema.allCases, id: \.self) { Text($0.nombre) } } label: { Label("Tema", systemImage: "circle.lefthalf.filled") }
                Picker(selection: $ajustes.movimiento) { ForEach(Movimiento.allCases, id: \.self) { Text($0.nombre) } } label: { Label("Animaciones", systemImage: "sparkles") }
                Picker(selection: $ajustes.inicio) { ForEach(Inicio.allCases, id: \.self) { Text($0.nombre) } } label: { Label("Abrir la app en", systemImage: "house") }
            }
            Section {
                Picker(selection: $ajustes.refresco) { ForEach([15, 30, 60], id: \.self) { Text("\($0) s") } } label: { Label("Actualizar tiempos cada", systemImage: "arrow.clockwise") }
                Picker(selection: $ajustes.avisoMin) { ForEach([2, 3, 5, 7, 10], id: \.self) { Text("\($0) min") } } label: { Label("Avisarme por defecto", systemImage: "bell") }
                Toggle(isOn: $ajustes.verParadas) { Label("Paradas en el mapa", systemImage: "mappin.and.ellipse") }
                Picker(selection: $ajustes.idioma) { ForEach(Idioma.allCases, id: \.self) { Text($0.nombre) } } label: { Label("Idioma de líneas y avisos", systemImage: "character.bubble") }
            } header: { Text("Tiempos y mapa") } footer: { Text("El idioma cambia los textos que da STELA: los avisos y la información de cada línea") }
            Section {
                Toggle(isOn: $ajustes.desvios) {
                    Label { VStack(alignment: .leading) { Text("Desvíos de tus líneas"); Text("Te avisa cuando STELA publique un desvío u obra en las líneas de tus favoritas").font(.caption).foregroundStyle(.secondary) } }
                          icon: { Image(systemName: "exclamationmark.triangle") }
                }
                .onChange(of: ajustes.desvios) { _, on in
                    if on { Task { _ = await Alertas.shared.permiso(); await Segundo.revisarDesvios() } }
                }
                Button { UIApplication.shared.open(URL(string: UIApplication.openNotificationSettingsURLString)!) } label: { Label("Notificaciones del iPhone", systemImage: "bell.badge") }
            } header: { Text("Avisos") } footer: { Text("iOS decide cuándo deja a la app mirar en segundo plano: los desvíos pueden tardar un rato en llegar") }
            Section("Datos") {
                Button { Task { await red.borrarCache(); borrado = true } } label: { Label(borrado ? "Caché borrada" : "Borrar caché", systemImage: borrado ? "checkmark" : "trash") }
                Button(role: .destructive) { confirmar = true } label: { Label("Borrar favoritas", systemImage: "star.slash") }
                    .disabled(favs.lista.isEmpty)
                    .confirmationDialog("¿Borrar tus \(favs.lista.count) favoritas?", isPresented: $confirmar, titleVisibility: .visible) {
                        Button("Borrar favoritas", role: .destructive) { favs.lista = [] }
                    } message: { Text("No se puede deshacer") }
            }
            Section {
                Text("Bus Compostela es una app no oficial, sin relación con STELA, Monbus ni con el Concello de Santiago. Los tiempos y posiciones son los que publica STELA en bus.stela.gal; el interurbano, los de la Xunta. Mapa © Apple")
                    .font(.footnote).foregroundStyle(.secondary)
                Link(destination: URL(string: "https://bus.stela.gal")!) { Label("Web de STELA", systemImage: "safari") }
                LabeledContent("Versión", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            } header: { Text("Acerca de") }
        }
        .navigationTitle("Ajustes")
        .sheet(isPresented: $verTarifas) { NavigationStack { TarifasView() }.presentationDragIndicator(.visible) }
    }
}
