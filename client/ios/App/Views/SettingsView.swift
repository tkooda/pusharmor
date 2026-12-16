import SwiftUI
import PushArmorCore

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @State private var renaming = false
    @State private var confirmDeleteAccount = false
    @AppStorage(AppearancePreference.storageKey) private var appearance = AppearancePreference.system.rawValue
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    /// Opened as a sheet from the gear on the Log in and Logged out screens: Done closes it.
    private let showsDone: Bool

    init(showsDone: Bool = false) { self.showsDone = showsDone }

    private var dayChoices: [Int] { Array(Set([1, 7, 14, 30, 90, 180, 365, model.historyDays])).sorted() }
    private var email: String? { model.me?.signedInEmail }
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                // This device and its rename live here, not in Devices (F25); logged out, the
                // device name and account rows hide.
                if model.phase == .main {
                    Section("Device name") {
                        // Inline rename: Rename turns the name into a field, with Cancel and Save.
                        // Large text: Cancel and Save go below the field, so neither label wraps.
                        let stack = renaming && typeSize >= .xxLarge
                        let row = stack ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
                        row {
                            if renaming {
                                TextField("Name this device", text: $name)
                                    .autocorrectionDisabled()
                                    .focused($nameFocused)
                                    .submitLabel(.done)
                                    .onSubmit(saveName)
                                    .onAppear { nameFocused = true }
                                HStack(spacing: 16) {
                                    Button("Cancel") { renaming = false }
                                    Button("Save", action: saveName)
                                }
                                .lineLimit(1)
                                .fixedSize()
                            } else {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text((model.me?.name).map(DeviceName.display) ?? "This device")
                                    if let id = model.me?.id {
                                        Text("Device ID: " + Ids.deviceId(id.raw))
                                            .font(.subheadline)
                                            .foregroundColor(.secondaryText)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { if let id = model.me?.id { model.copyDeviceId(id.raw) } }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint("Copies the device ID")
                                Spacer(minLength: 8)
                                Button("Rename") {
                                    name = model.me?.name ?? ""
                                    renaming = true
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        if let e = email {
                            // Dim label, the address on its own line, truncated in the middle.
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Logged in as")
                                    .font(.footnote)
                                    .foregroundColor(.secondaryText)
                                Text(e)
                                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                                    .truncationMode(.middle)
                            }
                            .accessibilityElement(children: .combine)
                            if e.lowercased().hasSuffix("@privaterelay.appleid.com") {
                                Text(S.relayHelp).font(.caption).foregroundColor(.secondaryText)
                            }
                        }
                    }
                }

                Section {
                    Picker("Theme", selection: Binding(
                        get: { AppearancePreference(stored: appearance) },
                        set: { appearance = $0.rawValue }
                    )) {
                        ForEach(AppearancePreference.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Dark uses a true black background.")
                }

                Section("Sending") {
                    Toggle("Show an \"All\" button when choosing devices", isOn: boolBinding(SettingKey.showAll, true))
                }

                Section("Notifications") {
                    if model.notificationsOff {
                        Text(S.notificationsOff).foregroundColor(.errorText)
                        Button("Open notification settings") { model.openNotificationSettings() }
                    } else {
                        Label {
                            Text("Notifications are on")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success)
                        }
                    }
                    // Was Always hide content, inverted; lock screen applies only while content shows.
                    Toggle(S.showContentSwitch, isOn: boolBinding(SettingKey.showContent, true))
                    Text("When off, every notification shows \"New message from\" and the device name, with no content.")
                        .font(.caption).foregroundColor(.secondaryText)
                    Toggle(S.lockScreenSwitch, isOn: boolBinding(SettingKey.lockShow, true))
                        .disabled(!model.boolSetting(SettingKey.showContent, true))
                    Text("Follows the iOS Show Previews setting. Set it to When Unlocked to hide content on the lock screen. Your Apple Watch follows this choice.")
                        .font(.caption).foregroundColor(.secondaryText)
                }

                FileSettingsSection()

                Section("History") {
                    Picker("Delete messages older than", selection: Binding(
                        get: { model.historyDays },
                        set: { model.setHistoryDays($0) }
                    )) {
                        ForEach(dayChoices, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
                    }
                    Toggle("Sync deletions", isOn: boolBinding(SettingKey.syncDeletions, true))
                    Text("Manually deleting on this device will also delete on your other devices.")
                        .font(.caption).foregroundColor(.secondaryText)
                }

                if model.phase == .main {
                    Section("Account") {
                        // One centered row, Delete account then Log out. Log out acts at once.
                        // Stacks at large text sizes.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 32) { accountButtons }
                            VStack(spacing: 12) { accountButtons }
                        }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity)
                        if let c = model.caption {
                            StepProgressView(caption: c)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }

                Section {
                    HStack(spacing: 8) {
                        BrandTileView(size: 30)
                        Wordmark(size: 22)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                    Text("License: AGPL-3.0")
                    if let u = URL(string: "https://github.com/pusharmor/pusharmor") {
                        Link("Source", destination: u)
                    }
                    if let u = URL(string: "https://pusharmor.com/privacy") {
                        Link("Privacy policy", destination: u)
                    }
                } header: {
                    Text("About")
                } footer: {
                    Button { model.copy(VersionText.copyValue(version)) } label: {
                        Text(VersionText.make(version))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy version")
                    .foregroundStyle(.secondary)
                }
            }
            // Like the other tabs: the last About row ends clear of the floating tab bar.
            .contentMargins(.bottom, 12, for: .scrollContent)
            .navigationTitle("Settings")
            .toolbar {
                if showsDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            // standard alerts; Cancel and the destructive action are placed by the system
            .alert("Delete account?", isPresented: $confirmDeleteAccount) {
                Button("Cancel", role: .cancel) {}
                Button("Log in to delete", role: .destructive) { model.phase = .signIn(.deleteAccount) }
            } message: {
                Text("You must log in again to confirm. This cannot be undone.")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { ToastBanner() }
        }
    }

    @ViewBuilder private var accountButtons: some View {
        Button("Delete account", role: .destructive) { confirmDeleteAccount = true }
        Button("Log out") { Task { await model.signOut() } }
    }

    private func saveName() {
        // renaming is false once a save ran: Enter and Save together submit once. A name that
        // breaks the rule shows why and the field stays open.
        guard renaming else { return }
        let c = DeviceName.checkInput(name)
        guard let n = c.name else { model.toast = c.error; return }
        // another device already has this exact name: say which, and keep the field open
        if n != model.me?.name, let q = DeviceName.usedBy(n, peers: model.peers) {
            model.toast = S.nameUsed(PeerLabel.label(q), q.id)
            return
        }
        renaming = false
        if n != model.me?.name { Task { await model.rename(n) } }
    }

    private func boolBinding(_ key: String, _ def: Bool) -> Binding<Bool> {
        Binding(
            get: { model.boolSetting(key, def) },
            set: { model.setBool(key, $0) }
        )
    }
}

/// The step of a running login, log out, or account delete: log out and counted steps as a bar
/// with the step under it, any other step as a spinner with its step.
struct StepProgressView: View {
    @EnvironmentObject var model: AppModel
    let caption: String

    var body: some View {
        if caption == S.stepLoggingOut, let done = model.logoutDone {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(done), total: Double(AppModel.logoutSteps))
                    .progressViewStyle(.linear)
                Text(caption)
                    .font(.caption)
                    .foregroundColor(.secondaryText)
            }
        } else if let done = model.stepDone, model.stepTotal > 1 {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(done), total: Double(model.stepTotal))
                    .progressViewStyle(.linear)
                Text(caption)
                    .font(.caption)
                    .foregroundColor(.secondaryText)
            }
        } else {
            ProgressView(caption)
        }
    }
}
