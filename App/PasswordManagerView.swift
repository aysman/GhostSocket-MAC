import SwiftUI
import MRNGCore

/// Central credential vault management window (equivalent to MobaXterm Passwords).
struct PasswordManagerSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var vault = VaultStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var selectedCredentialID: UUID?
    @State private var editingCredential: VaultCredential?
    @State private var isCreatingNew: Bool = false

    @State private var masterPasswordInput: String = ""
    @State private var showMasterSetupSheet: Bool = false
    @State private var showRemoveMasterSheet: Bool = false
    @State private var errorMessage: String?

    private var filteredCredentials: [VaultCredential] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vault.credentials }
        return vault.credentials.filter {
            $0.name.lowercased().contains(q) ||
            $0.username.lowercased().contains(q) ||
            $0.domain.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if vault.isLocked {
                lockedView
            } else {
                unlockedContent
            }

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Zamknij") { self.errorMessage = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08))
            }

            Divider()
            footerBar
        }
        .frame(width: 680, height: 470)
        .sheet(item: $editingCredential) { cred in
            CredentialEditorModal(credential: cred, isNew: isCreatingNew) { saved in
                do {
                    try vault.upsert(saved)
                    selectedCredentialID = saved.id
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showMasterSetupSheet) {
            MasterVaultSetupModal { newPass, enableTouchID in
                do {
                    try vault.setMasterPassword(newPass, enableBiometrics: enableTouchID)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showRemoveMasterSheet) {
            RemoveMasterVaultModal { currentPass in
                do {
                    try vault.removeMasterPassword(currentPassword: currentPass)
                    errorMessage = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Menedżer haseł (Credential Vault)")
                    .font(.headline)
                Text("Centralny magazyn poświadczeń w pęku kluczy macOS — zmiana hasła aktualizuje wszystkie powiązane sesje.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if vault.hasMasterPassword && !vault.isLocked {
                Button {
                    vault.lock()
                } label: {
                    Label("Zablokuj", systemImage: "lock.fill")
                }
                .help("Natychmiast wyczyść klucz z pamięci RAM i zablokuj magazyn")
            }
        }
        .padding(16)
    }

    private var lockedView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text("Magazyn haseł jest zablokowany")
                .font(.title3.weight(.semibold))
            Text("Podaj hasło główne magazynu lub użyj Touch ID, aby wyświetlić i edytować zapisane poświadczenia.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 8) {
                SecureField("Hasło główne magazynu…", text: $masterPasswordInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit { unlockWithPassword() }

                Button("Odblokuj") {
                    unlockWithPassword()
                }
                .buttonStyle(.borderedProminent)
                .disabled(masterPasswordInput.isEmpty)
            }

            if vault.isBiometricsEnabled {
                Button {
                    Task {
                        do {
                            try await vault.unlockWithBiometrics()
                            masterPasswordInput = ""
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Odblokuj przez Touch ID", systemImage: "touchid")
                }
            }
            Spacer()
        }
        .padding(24)
        .onAppear {
            if vault.isBiometricsEnabled {
                Task {
                    try? await vault.unlockWithBiometrics()
                }
            }
        }
    }

    private var unlockedContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Szukaj po nazwie, loginie lub domenie…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Button {
                    isCreatingNew = true
                    editingCredential = VaultCredential(name: "", username: "", domain: "", password: "")
                } label: {
                    Label("Dodaj", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    if let id = selectedCredentialID, let item = vault.credential(for: id) {
                        isCreatingNew = false
                        editingCredential = item
                    }
                } label: {
                    Label("Edytuj", systemImage: "pencil")
                }
                .disabled(selectedCredentialID == nil)

                Button(role: .destructive) {
                    if let id = selectedCredentialID {
                        do {
                            try vault.delete(id: id)
                            selectedCredentialID = nil
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Usuń", systemImage: "trash")
                }
                .disabled(selectedCredentialID == nil)
            }
            .padding(12)

            Divider()

            if filteredCredentials.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "person.badge.key")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(vault.credentials.isEmpty
                         ? "Brak zapisanych poświadczeń. Kliknij „Dodaj”, aby utworzyć pierwszy wpis."
                         : "Brak wyników pasujących do filtra.")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                List(selection: $selectedCredentialID) {
                    ForEach(filteredCredentials) { item in
                        HStack(spacing: 12) {
                            Image(systemName: "key.horizontal.fill")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.body.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(item.domain.isEmpty ? item.username : "\(item.domain)\\\(item.username)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    let count = usageCount(for: item.id)
                                    if count > 0 {
                                        Text("• używane w \(count) sesjach")
                                            .font(.caption2)
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            Spacer()
                            Text(item.updatedAt, style: .date)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 3)
                        .tag(item.id)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            selectedCredentialID = item.id
                            isCreatingNew = false
                            editingCredential = item
                        }
                        .onTapGesture {
                            selectedCredentialID = item.id
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if vault.hasMasterPassword {
                Label("Ochrona Master Password: Włączona", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)

                if !vault.isLocked {
                    Toggle("Touch ID", isOn: Binding(
                        get: { vault.isBiometricsEnabled },
                        set: { enabled in
                            do {
                                try vault.setBiometricsEnabled(enabled)
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.caption)

                    Button("Zmień Master Password…") {
                        showMasterSetupSheet = true
                    }
                    .font(.caption)

                    Button("Wyłącz Master Password…") {
                        showRemoveMasterSheet = true
                    }
                    .font(.caption)
                }
            } else {
                Label("Szyfrowanie sprzętowe Keychain (bez hasła głównego)", systemImage: "shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("Ustaw Master Password…") {
                    showMasterSetupSheet = true
                }
                .font(.caption)
            }

            Spacer()

            Button("Gotowe") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func unlockWithPassword() {
        do {
            try vault.unlock(withMasterPassword: masterPasswordInput)
            masterPasswordInput = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func usageCount(for credentialID: UUID) -> Int {
        guard let doc = model.doc else { return 0 }
        let target = credentialID.uuidString.lowercased()
        return doc.allNodes().filter {
            ($0.attributes[MRNGNode.credentialIdAttribute] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target
        }.count
    }
}

/// Modal sheet for adding or editing a single credential vault entry.
struct CredentialEditorModal: View {
    @State var credential: VaultCredential
    let isNew: Bool
    let onSave: (VaultCredential) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var revealPassword: Bool = false

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .foregroundStyle(.secondary)
            .frame(width: 110, alignment: .trailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Nowe poświadczenie" : "Edytuj poświadczenie")
                .font(.headline)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    fieldLabel("Nazwa")
                    TextField("np. Admin AD, Root Linux", text: $credential.name)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    fieldLabel("Użytkownik")
                    TextField("np. administrator", text: $credential.username)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    fieldLabel("Domena")
                    TextField("opcjonalnie", text: $credential.domain)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    fieldLabel("Hasło")
                    Group {
                        if revealPassword {
                            TextField("", text: $credential.password)
                        } else {
                            SecureField("", text: $credential.password)
                        }
                    }
                    .textFieldStyle(.roundedBorder)

                    Button {
                        revealPassword.toggle()
                    } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(revealPassword ? "Ukryj hasło" : "Pokaż hasło")
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Anuluj") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Zapisz") {
                    var trimmed = credential
                    trimmed.name = trimmed.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(trimmed)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(credential.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          credential.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 450)
    }
}

/// Modal sheet for setting or changing the vault master password.
private struct MasterVaultSetupModal: View {
    let onConfirm: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pass1: String = ""
    @State private var pass2: String = ""
    @State private var enableTouchID: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ustaw Master Password magazynu")
                .font(.headline)
            Text("Wszystkie poświadczenia w Keychain zostaną dodatkowo zaszyfrowane kluczem AES-256-GCM wyprowadzonym z tego hasła.")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("Nowe hasło główne:", text: $pass1)
                .textFieldStyle(.roundedBorder)
            SecureField("Powtórz hasło główne:", text: $pass2)
                .textFieldStyle(.roundedBorder)
            Toggle("Zezwól na odblokowanie przez Touch ID", isOn: $enableTouchID)
                .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Anuluj") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Zastosuj") {
                    onConfirm(pass1, enableTouchID)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(pass1.isEmpty || pass1 != pass2)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

/// Modal sheet for disabling vault master password protection.
private struct RemoveMasterVaultModal: View {
    let onConfirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var currentPass: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Wyłącz Master Password magazynu")
                .font(.headline)
            Text("Podaj obecne hasło główne sejfu, aby zdjąć dodatkową warstwę szyfrowania.")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("Obecne hasło główne:", text: $currentPass)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Anuluj") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Wyłącz") {
                    onConfirm(currentPass)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(currentPass.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}

/// Sheet prompting to unlock the vault before opening a connection that requires a VaultStore entry.
struct VaultUnlockSheet: View {
    let targetNode: MRNGNode
    @EnvironmentObject var model: AppModel
    @ObservedObject private var vault = VaultStore.shared
    @State private var password: String = ""
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color.accentColor)

            Text("Odblokuj magazyn haseł")
                .font(.headline)

            Text("Połączenie „\(targetNode.name)” korzysta z poświadczeń zapisanych w magazynie haseł.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            SecureField("Hasło główne magazynu…", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .onSubmit { unlockAndConnect() }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 10) {
                Button("Anuluj") {
                    model.pendingVaultUnlockNode = nil
                }
                .keyboardShortcut(.cancelAction)

                if vault.isBiometricsEnabled {
                    Button {
                        Task {
                            do {
                                try await vault.unlockWithBiometrics()
                                continueConnect()
                            } catch {
                                errorText = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("Touch ID", systemImage: "touchid")
                    }
                }

                Button("Odblokuj i połącz") {
                    unlockAndConnect()
                }
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 380)
        .onAppear {
            if vault.isBiometricsEnabled {
                Task {
                    if (try? await vault.unlockWithBiometrics()) != nil {
                        continueConnect()
                    }
                }
            }
        }
    }

    private func unlockAndConnect() {
        do {
            try vault.unlock(withMasterPassword: password)
            continueConnect()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func continueConnect() {
        let node = targetNode
        model.pendingVaultUnlockNode = nil
        model.connect(node)
    }
}
