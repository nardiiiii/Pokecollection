import SwiftData
import SwiftUI

/// Menu per cambiare profilo. `compact`: solo l'emoji in un cerchio (accanto all'ingranaggio della Collezione).
struct ProfileMenu: View {
    enum Style { case pill, header }
    /// `.header`: grande, in cima alla Home al posto del saluto.
    var style: Style = .pill
    @Environment(ProfileStore.self) private var profiles
    @State private var showManager = false

    var body: some View {
        Menu {
            ForEach(profiles.profiles) { profile in
                Button {
                    withAnimation(.snappy) { profiles.currentID = profile.id }
                } label: {
                    if profile.id == profiles.currentID {
                        Label("\(profile.emoji) \(profile.name)", systemImage: "checkmark")
                    } else {
                        Text("\(profile.emoji) \(profile.name)")
                    }
                }
            }
            Divider()
            Button { showManager = true } label: { Label("Gestisci profili", systemImage: "person.2") }
        } label: {
            if style == .header {
                // Solo l'icona del profilo (grande come l'anello del Pokédex) e la freccia rossa.
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(Color(.secondarySystemGroupedBackground))
                            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                        Text(profiles.current.emoji).font(.system(size: 28))
                    }
                    .frame(width: 58, height: 58)
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(Theme.accent)
                }
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 6) {
                    Text(profiles.current.emoji)
                    Text(profiles.current.name).font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }
        }
        .tint(.primary)
        .accessibilityLabel("Profilo: \(profiles.current.name)")
        .sheet(isPresented: $showManager) { ProfilesView() }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-openProfiles") { showManager = true } }
        #endif
    }
}

/// Elenco dei profili: crea, rinomina, cambia emoji, elimina.
struct ProfilesView: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ProfileStore.Profile?
    @State private var creating = false
    @State private var toDelete: ProfileStore.Profile?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(profiles.profiles) { profile in
                        HStack(spacing: 12) {
                            Text(profile.emoji).font(.title2)
                                .frame(width: 44, height: 44)
                                .background(Theme.accentSoft, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name).font(.body.weight(.semibold))
                                Text(profile.id == ProfileStore.mainID ? "Collezione · principale" : profile.kind.title)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if profile.id == profiles.currentID {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).font(.title3)
                            }
                            // Modifica / elimina sempre a portata di mano (non solo scorrendo).
                            Menu {
                                Button { editing = profile } label: { Label("Modifica nome e icona", systemImage: "pencil") }
                                if profile.id != ProfileStore.mainID {
                                    Button(role: .destructive) { toDelete = profile } label: { Label("Elimina profilo", systemImage: "trash") }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { profiles.currentID = profile.id }
                        .swipeActions(edge: .trailing) {
                            if profile.id != ProfileStore.mainID {
                                Button(role: .destructive) { toDelete = profile } label: { Label("Elimina", systemImage: "trash") }
                            }
                            Button { editing = profile } label: { Label("Modifica", systemImage: "pencil") }
                                .tint(.orange)
                        }
                    }
                    Button { creating = true } label: {
                        Label("Nuovo profilo", systemImage: "plus.circle.fill").font(.body.weight(.semibold))
                    }
                } footer: {
                    Text("Ogni profilo ha carte, sigillati, spese e grafici separati. Impostazioni e widget sono in comune. Tocca un profilo per aprirlo, tocca ⋯ per cambiarne nome e icona o eliminarlo. Per spostare una carta, aprila e usa \"Sposta in un altro profilo\".")
                }
            }
            .navigationTitle("Profili")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } }
            }
            .sheet(isPresented: $creating) { ProfileEditor(profile: nil) }
            .sheet(item: $editing) { ProfileEditor(profile: $0) }
            .deleteProfileConfirmation(profile: $toDelete) { profiles.delete($0) }
        }
    }
}

/// Nome ed emoji di un profilo (nuovo o esistente).
struct ProfileEditor: View {
    var profile: ProfileStore.Profile?
    @Environment(ProfileStore.self) private var profiles
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var emoji = ProfileStore.emojis[1]
    @State private var kind: ProfileStore.Kind = .collection
    @State private var toDelete: ProfileStore.Profile?

    var body: some View {
        NavigationStack {
            Form {
                Section("Nome") {
                    TextField("Es. Doppioni", text: $name)
                }
                Section {
                    if let profile {
                        // Il tipo non si cambia dopo la creazione: dentro cambiano schede e conti.
                        Label(profile.kind.title, systemImage: profile.kind.icon)
                            .foregroundStyle(.primary)
                    } else {
                        ForEach(ProfileStore.Kind.allCases) { option in
                            Button { kind = option } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: option.icon)
                                        .font(.title3)
                                        .foregroundStyle(kind == option ? .white : Theme.accent)
                                        .frame(width: 44, height: 44)
                                        .background(kind == option ? AnyShapeStyle(Theme.heroGradient) : AnyShapeStyle(Theme.accentSoft),
                                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                        Text(option.explanation).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: kind == option ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(kind == option ? Theme.accent : Color.secondary.opacity(0.4))
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("Tipo di profilo")
                } footer: {
                    Text(profile == nil
                         ? "Il tipo non si potrà cambiare dopo la creazione."
                         : "Il tipo è stato scelto alla creazione e non si può cambiare.")
                }
                if let profile, profile.id != ProfileStore.mainID {
                    Section {
                        Button(role: .destructive) { toDelete = profile } label: {
                            Label("Elimina profilo", systemImage: "trash")
                        }
                    }
                }
                Section("Icona") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 10) {
                        ForEach(ProfileStore.emojis, id: \.self) { item in
                            Button { emoji = item } label: {
                                Text(item).font(.title2)
                                    .frame(width: 44, height: 44)
                                    .background(emoji == item ? Theme.accentSoft : Color.clear, in: Circle())
                                    .overlay(Circle().stroke(emoji == item ? Theme.accent : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(profile == nil ? "Nuovo profilo" : "Modifica profilo")
            .deleteProfileConfirmation(profile: $toDelete) { deleted in
                profiles.delete(deleted)
                dismiss()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(profile == nil ? "Crea" : "Salva") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard let profile else { return }
                name = profile.name
                emoji = profile.emoji
            }
        }
        .presentationDetents([.large])
    }

    private func save() {
        if var profile {
            profile.name = name.trimmingCharacters(in: .whitespaces)
            profile.emoji = emoji
            profiles.update(profile)
        } else {
            profiles.add(name: name, emoji: emoji, kind: kind)
        }
        dismiss()
    }
}

/// Eliminazione di un profilo con doppia conferma: prima la scelta, poi un avviso definitivo.
private struct DeleteProfileConfirmation: ViewModifier {
    @Binding var profile: ProfileStore.Profile?
    var onDelete: (ProfileStore.Profile) -> Void
    @State private var askFirst = false
    @State private var askSecond = false
    @State private var pending: ProfileStore.Profile?

    func body(content: Content) -> some View {
        content
            .onChange(of: profile) { _, new in
                guard let new else { return }
                pending = new
                askFirst = true
                profile = nil
            }
            .confirmationDialog("Eliminare il profilo \"\(pending?.name ?? "")\"?", isPresented: $askFirst, titleVisibility: .visible) {
                Button("Elimina profilo", role: .destructive) {
                    // Il secondo avviso si apre appena si chiude il primo.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        askSecond = true
                    }
                }
                Button("Annulla", role: .cancel) { pending = nil }
            } message: {
                Text("Carte, sigillati, vendite, spese e grafici di questo profilo verranno cancellati.")
            }
            .alert("Sei sicuro?", isPresented: $askSecond) {
                Button("Annulla", role: .cancel) { pending = nil }
                Button("Elimina definitivamente", role: .destructive) {
                    if let pending { onDelete(pending) }
                    pending = nil
                }
            } message: {
                Text("Il profilo \"\(pending?.name ?? "")\" e tutti i suoi dati verranno eliminati per sempre. Non si può annullare.")
            }
    }
}

extension View {
    func deleteProfileConfirmation(profile: Binding<ProfileStore.Profile?>, onDelete: @escaping (ProfileStore.Profile) -> Void) -> some View {
        modifier(DeleteProfileConfirmation(profile: profile, onDelete: onDelete))
    }
}


/// "Sposta in un altro profilo": profilo di destinazione, quante copie e il costo di ogni copia
/// (già compilato con il prezzo pagato). Le copie spostate spariscono da qui e compaiono di là.
struct MoveToProfileSheet: View {
    var name: String
    var available: Int
    var unitCost: Double?
    var marketValue: Double?
    var onConfirm: (_ profileID: String, _ quantity: Int, _ unitCost: Double?) -> Void

    @Environment(ProfileStore.self) private var profiles
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var target: String?
    @State private var quantity = 1
    @State private var costText = ""
    @State private var didLoad = false

    private var others: [ProfileStore.Profile] { profiles.profiles.filter { $0.id != profiles.currentID } }
    private var cost: Double? {
        var cleaned = costText.trimmingCharacters(in: .whitespaces)
        if cleaned.contains(",") { cleaned = cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(cleaned)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(others) { profile in
                        Button { target = profile.id } label: {
                            HStack(spacing: 12) {
                                Text(profile.emoji).font(.title2)
                                    .frame(width: 40, height: 40)
                                    .background(Theme.accentSoft, in: Circle())
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(profile.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                    Text(profile.kind.title).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: target == profile.id ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(target == profile.id ? Theme.accent : Color.secondary.opacity(0.4))
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("Sposta in")
                }

                Section {
                    if available > 1 {
                        Stepper("Copie da spostare: \(quantity) di \(available)", value: $quantity, in: 1...available)
                    }
                    HStack {
                        Text("Costo per copia")
                        Spacer()
                        TextField("0,00", text: $costText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 110)
                        Text(settings.currency).foregroundStyle(.secondary)
                    }
                    if unitCost == nil, let marketValue {
                        Button("Usa il valore attuale (\(settings.money(marketValue)))") {
                            costText = marketValue.formatted(.number.precision(.fractionLength(2)).locale(.app))
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text(name)
                } footer: {
                    Text("Il costo è il prezzo pagato: nell'altro profilo serve per calcolare guadagno e investito. "
                         + (quantity >= available ? "La carta non resterà in questo profilo." : "Le altre copie restano qui."))
                }
            }
            .navigationTitle("Sposta in un altro profilo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sposta") {
                        guard let target else { return }
                        dismiss()
                        onConfirm(target, quantity, costText.isEmpty ? nil : cost)
                    }
                    .disabled(target == nil)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                target = others.count == 1 ? others[0].id : nil
                quantity = available
                costText = unitCost.map { $0.formatted(.number.precision(.fractionLength(2)).locale(.app)) } ?? ""
            }
        }
    }
}
