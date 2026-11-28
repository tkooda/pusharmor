import SwiftUI
import PushArmorCore

struct PeersView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseId: String?
    @State private var pulseOn = false
    @State private var showPairHowTo = false
    @State private var rejectedOpen = false
    /// A pull-to-refresh is running: the system refresh control is the only spinner.
    @State private var pulling = false

    /// Rejected peers are hidden; removed peers show only while History still holds rows from them.
    private var visible: [Peer] {
        DeviceList.visible(model.peers, withHistory: Set(model.history.compactMap { $0.peerId }))
    }

    var body: some View {
        if model.needsFirstPair {
            FirstPairView()
        } else {
            devices
        }
    }

    @ViewBuilder private var devices: some View {
        // Pairing, Waiting to pair, Paired devices, then Rejected devices; each hidden when
        // empty. A peer in a pairing shows only its card, never a second row.
        let s = DeviceList.sections(visible, open: Set(model.pairings.keys),
                                    again: Set(visible.filter { model.offersPairAgain($0) }.map { $0.id.text }))
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if !s.pairing.isEmpty {
                        Section("Pairing") {
                            ForEach(s.pairing, id: \.id.text) { p in card(p) }
                        }
                    }
                    if !s.waiting.isEmpty {
                        Section("Waiting to pair") {
                            ForEach(s.waiting, id: \.id.text) { p in card(p) }
                        }
                    }
                    if s.waiting.isEmpty && s.pairing.isEmpty && s.paired.isEmpty {
                        Section {
                            emptyState
                                .listRowBackground(Color.clear)
                        }
                    } else if !s.paired.isEmpty {
                        Section("Paired devices") {
                            ForEach(s.paired, id: \.id.text) { p in
                                PeerRowView(p: p)
                                .id(p.id.text)
                                .listRowBackground(pulseBackground(p))
                            }
                        }
                    }
                    Section {
                        Button {
                            instantly { showPairHowTo = true }
                        } label: {
                            Label("Pair a new device", systemImage: "plus.circle")
                        }
                    }
                    RejectedSection(isExpanded: $rejectedOpen)
                }
                .sheet(isPresented: $showPairHowTo) { PairHowToView() }
                .contentMargins(.bottom, 12, for: .scrollContent)
                .refreshable {
                    pulling = true
                    await model.refresh()
                    pulling = false
                }
                .navigationTitle("Devices")
                .safeAreaInset(edge: .bottom, spacing: 0) { ToastBanner() }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if model.refreshing && !pulling {
                            HStack(spacing: 6) {
                                ProgressView(value: Double(model.refreshDone), total: Double(Core.refreshSteps))
                                    .progressViewStyle(.linear)
                                    .frame(width: 44)
                                    .accessibilityLabel(S.stepUpdatingDevices)
                                Text(S.stepUpdatingDevices)
                                    .font(.caption)
                                    .foregroundColor(.secondaryText)
                            }
                        } else {
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                Button { Task { await model.refresh() } } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .accessibilityLabel("Refresh")
                                .disabled(ctx.date < model.refreshGreyUntil)
                            }
                        }
                    }
                }
                .onAppear { highlight(proxy) }
                .onChange(of: model.highlightPeer) { _, _ in highlight(proxy) }
            }
        }
    }

    private func card(_ p: Peer) -> some View {
        PairingCardView(p: p)
            .id(p.id.text)
            .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 4, trailing: 16))
            .listRowBackground(pulseBackground(p))
    }

    private func pulseBackground(_ p: Peer) -> Color? {
        pulseId == p.id.text && pulseOn ? Color.accentColor.opacity(0.25) : nil
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            DevicesIllustration()
            Text("No devices yet")
                .font(.title2.weight(.semibold))
            Text(S.noPeersBody)
                .font(.subheadline)
                .foregroundColor(.secondaryText)
                .multilineTextAlignment(.center)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Button { Task { await model.refresh() } } label: {
                    Text("Refresh")
                        .foregroundStyle(Color.iconTileFg)
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.iconTileBg)
                .controlSize(.large)
                .frame(minHeight: 44)
                .disabled(ctx.date < model.refreshGreyUntil)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private func highlight(_ proxy: ScrollViewProxy) {
        guard let id = model.highlightPeer else { return }
        model.highlightPeer = nil
        pulseId = id
        withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(id, anchor: .center) }
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if reduceMotion {
                pulseOn = true
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                pulseOn = false
            } else {
                withAnimation(.easeInOut(duration: 0.35)) { pulseOn = true }
                try? await Task.sleep(nanoseconds: 450_000_000)
                withAnimation(.easeInOut(duration: 0.35)) { pulseOn = false }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            pulseId = nil
        }
    }
}

/// The "Pair a new device" how-to (F30): pairing starts from the new device's row here.
struct PairHowToView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(S.pairHowTo1, systemImage: "1.circle.fill")
                    Label(S.pairHowTo2, systemImage: "2.circle.fill")
                    Label(S.pairHowTo3, systemImage: "3.circle.fill")
                }
            }
            .navigationTitle("Pair a new device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { instantly { dismiss() } }
                }
            }
        }
        // the steps need the full height at the largest text sizes
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium])
    }
}

/// Lines and buttons shared by the pairing card and the peer row: approve wait, cancel, notes.
struct PeerPendingLines: View {
    let p: Peer
    var showCancel = true
    /// The pairing card's title already says it awaits the other device.
    var showWaiting = true
    @EnvironmentObject var model: AppModel

    private var label: String { model.label(p) }

    var body: some View {
        if p.state == .approved && !p.approveVerified {
            if showWaiting { Text(S.waiting(label)).font(.subheadline) }
            if let r = p.approveResult, r != "sent", r != "stored", r != "denied" {
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    let ready = ctx.date.timeIntervalSince1970 >= Double((p.approveSentAt ?? 0) + 60)
                    Button("Send again") { Task { await model.approveSendAgain(p) } }
                        .buttonStyle(.bordered)
                        .disabled(!ready)
                }
            }
        }
        if showCancel && model.offersCancel(p) {
            Button("Cancel pairing request") { Task { await model.cancelPairing(p) } }
                .buttonStyle(.bordered)
                .disabled(model.busy.contains("cancelPairing:" + p.id.text))
        }
        if p.notPairedOnPeer {
            Text(p.declinedByPeer ? S.declinedBy(label) : S.notPairedOn(label))
                .font(.footnote)
                .foregroundColor(.secondaryText)
        }
        if p.note == PairNote.nameUnreadable.rawValue {
            failure(S.nameUnreadable(p.platform))
        } else if p.note == "failed" {
            failure(S.pairingFailed(label))
        } else if p.note == "timedOut" {
            failure(S.pairingTimedOut(label))
        }
    }

    private func failure(_ s: String) -> some View {
        Label(s, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundColor(.errorText)
    }
}

/// One card per peer in a pairing state (Pairing section).
struct PairingCardView: View {
    let p: Peer
    @EnvironmentObject var model: AppModel
    @State private var confirmRemove = false
    @State private var confirmDelete = false

    private var label: String { model.label(p) }
    /// A paired device that asks to pair again or rejected this device: a Waiting to pair card
    /// with its name, a status, and Reject and Pair (Pair cancels the old pairing first).
    private var again: Bool { model.offersPairAgain(p) }
    private var entry: PairingEntry? { again ? nil : model.pairings[p.id.text] }

    /// The name as shown when it is known; the titles name the platform otherwise.
    private var name: String? { p.name.map(DeviceName.display) }

    /// This device confirmed the codes and waits for the other device's answer.
    private var awaiting: Bool { entry != nil && p.state == .approved && !p.approveVerified }

    private var title: String {
        if again { return PeerLabel.label(p) }   // the card shows the ID, so never with it
        guard let e = entry else { return S.pairWith(name: name, platform: p.platform) }
        if awaiting { return S.awaitingResponse(name: name, platform: p.platform) }
        switch e.state {
        case .committed: return S.pairingWith(name: name, platform: p.platform)
        case .prompted where !e.authorized: return S.pairWith(name: name, platform: p.platform)
        case .prompted, .replied: return "Pairing..."
        case .shown: return S.pairWith(name: name, platform: p.platform)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                HStack(alignment: .top, spacing: 14) {
                    IconTile(platformSymbol(p.platform), size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text("ID: " + Ids.deviceId(p.id.raw))
                            .font(.subheadline)
                            .foregroundColor(.secondaryText)
                        if !awaiting, let c = p.created {
                            Text("Added: " + PeerLabel.addedDate(c))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if again {
                            StatusLine(kind: .notPaired, text: Core.pairAgainStatus(p))
                        } else if entry == nil {
                            StatusLine(kind: .notPaired, text: "Not paired")
                        }
                    }
                }
                // a tap copies this device's ID; the buttons below keep their own taps
                .contentShape(Rectangle())
                .onTapGesture { model.copyDeviceId(p.id.raw) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Copies the device ID")
                Spacer(minLength: 0)
                if (!p.pinned || again) && entry == nil {
                    // A peer not yet paired (or back under Waiting to pair) has no row under
                    // Paired devices: its switches and Remove live here.
                    // While it pairs, the card's own Cancel pairing request is its only action.
                    Menu { peerActions } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("More actions")
                    .padding(.top, -2)
                    .padding(.trailing, -10)
                }
            }

            // A local tick only re-renders, so the no-reply error shows on time (no network).
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    stateBlock
                    if !again { PeerPendingLines(p: p, showCancel: false, showWaiting: false) }
                    if entry == nil && p.platform == "cli" && !p.pinned && !p.hidden, let me = model.me?.id {
                        // The command never splits: it moves to its own line as a whole.
                        (Text(S.pairCommandPrefix(label)) + Text(S.pairCommand(me)).font(.system(.footnote, design: .monospaced)))
                            .font(.footnote)
                            .foregroundColor(.secondaryText)
                    }
                }
            }
            .padding(.top, 16)

            footer
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            // Long press: a shortcut to the same actions as the More actions button.
            if (!p.pinned || again) && entry == nil { peerActions }
        }
        .confirmationDialog(S.removeConfirm(label), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await model.remove(p) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(S.deleteMissingTitle(label), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await model.localDelete(p) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(S.deleteMissingMessage(label))
        }
    }

    private var peerActions: some View {
        PeerMenuItems(p: p, model: model, confirmRemove: $confirmRemove, confirmDelete: $confirmDelete)
    }

    private func denyButton(_ title: String = "Reject") -> some View {
        // Destructive role for VoiceOver; the outline and ink keep the design's neutral look.
        Button(role: .destructive) { Task { await model.deny(p) } } label: {
            Text(title)
        }
        .disabled(model.busy.contains("deny:" + p.id.text))
        .buttonStyle(OutlinedDenyButtonStyle())
    }

    /// The other device did not answer: an error and [Try again] in place of [Send again].
    @ViewBuilder
    private func noReplyBlock(_ e: PairingEntry) -> some View {
        Label(S.noReplyFrom(label) + "\n" + S.noReplyCheck, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundColor(.errorText)
        Button("Try again") { Task { await model.tryAgain(p) } }
            .buttonStyle(.bordered)
            .disabled(Int64(Date().timeIntervalSince1970) < e.notBefore || model.tryAgainGreyed(p.id.text))
    }

    @ViewBuilder
    private var stateBlock: some View {
        if let e = entry {
            switch e.state {
            case .committed where model.noReply(e, p), .replied where model.noReply(e, p):
                noReplyBlock(e)
            case .committed:
                Button("Send again") { Task { await model.sendAgain(p) } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canSendAgain(e) || model.busy.contains("sendAgain:" + p.id.text))
                if let hint = model.hintLine(e, p) {
                    Text(hint).font(.footnote).foregroundColor(.secondaryText)
                }
            case .prompted where !e.authorized:
                Text(S.newPeerWantsToPair).font(.subheadline).foregroundColor(.secondaryText)
                Button("Reply") { Task { await model.reply(p) } }
                    .buttonStyle(NeutralButtonStyle())
                    .disabled(model.busy.contains("reply:" + p.id.text))
            case .prompted, .replied:
                EmptyView()
            case .shown where awaiting:
                // This device confirmed: Codes match and Codes differ are gone; Cancel pairing
                // request below covers a change of mind.
                FingerprintPlate(code: p.fingerprint ?? "")
            case .shown:
                FingerprintPlate(code: p.fingerprint ?? "")
                    .onAppear { model.fingerprintShown(p) }
                ButtonPair {
                    Button("Codes match") { Task { _ = await model.approve(p) } }
                        .buttonStyle(TonalGreenButtonStyle())
                    .disabled(model.busy.contains("approve:" + p.id.text))
                } secondary: {
                    denyButton("Codes differ")
                }
                .padding(.top, 4)
            }
        } else if again {
            // Pair drops the old pairing and sends a new request; Reject moves it to Rejected devices.
            ButtonPair {
                Button("Pair") { Task { await model.pairAgain(p) } }
                    .buttonStyle(TonalGreenButtonStyle())
                    .disabled(model.pairAgainBusy.contains(p.id.text))
            } secondary: {
                denyButton()
            }
        } else {
            ButtonPair {
                Button("Pair") { Task { await model.pair(p) } }
                    .buttonStyle(TonalGreenButtonStyle())
                    .disabled(model.busy.contains("pair:" + p.id.text))
            } secondary: {
                denyButton()
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        let cancel = !again && model.offersCancel(p)
        let countdown = entry.flatMap { model.countdown($0) }
        if cancel || countdown != nil {
            Divider()
                .padding(.top, 12)
                .padding(.horizontal, -16)
            // The button and the time on one line; the time goes below the button when
            // they do not fit.
            ViewThatFits(in: .horizontal) {
                HStack {
                    footerButton(cancel)
                    Spacer()
                    footerTime(countdown)
                }
                VStack(alignment: .leading, spacing: 8) {
                    footerButton(cancel)
                    footerTime(countdown)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 44)
        } else {
            Color.clear.frame(height: 14)
        }
    }

    @ViewBuilder
    private func footerButton(_ cancel: Bool) -> some View {
        if cancel {
            Button("Cancel pairing request") { Task { await model.cancelPairing(p) } }
                .buttonStyle(.bordered)
                .disabled(model.busy.contains("cancelPairing:" + p.id.text))
                .font(.subheadline)
        }
    }

    @ViewBuilder
    private func footerTime(_ countdown: String?) -> some View {
        if let c = countdown {
            Text(S.timesOutIn(c))
                .font(.caption)
                .foregroundColor(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Rejected devices": collapsed at the bottom of the list, hidden when empty. [Pair] on a row
/// ends the rejection and starts pairing, as [Pair] on a new device does.
struct RejectedSection: View {
    @EnvironmentObject var model: AppModel
    @Binding var isExpanded: Bool

    var body: some View {
        let rejected = PeerLabel.sorted(DeviceList.rejected(model.peers))
        if !rejected.isEmpty {
            Section {
                DisclosureGroup("Rejected devices (\(rejected.count))", isExpanded: $isExpanded) {
                    ForEach(rejected, id: \.id.text) { p in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(alignment: .top, spacing: 14) {
                                IconTile(platformSymbol(p.platform))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(PeerLabel.label(p)).font(.body)
                                    Text("ID: " + Ids.deviceId(p.id.raw))
                                        .font(.subheadline)
                                        .foregroundColor(.secondaryText)
                                    if let c = p.created {
                                        Text("Added: " + PeerLabel.addedDate(c))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    StatusLine(kind: .notPaired, text: "Not paired")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            // a tap copies this device's ID; the Pair button keeps its own tap
                            .contentShape(Rectangle())
                            .onTapGesture { model.copyDeviceId(p.id.raw) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("Copies the device ID")
                            Button("Pair") { Task { await model.pair(p) } }
                                .buttonStyle(TonalGreenButtonStyle())
                                .disabled(model.busy.contains("pair:" + p.id.text))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

struct PeerRowView: View {
    let p: Peer
    @EnvironmentObject var model: AppModel
    /// Status icon glyph and frame: 14 and 16 pt at the default text size; they grow with the text.
    @ScaledMetric private var statusGlyph: CGFloat = 14
    @ScaledMetric private var statusFrame: CGFloat = 16
    @State private var confirmRemove = false
    @State private var confirmDelete = false

    private var label: String { model.label(p) }
    private var removed: Bool { p.state == .removed }
    private var greyed: Bool { removed || p.missing || !p.reachable }

    private var status: (kind: StatusKind, text: String) {
        if p.missing { return (.off, "(missing)") }
        if p.loggedOut { return (.off, "Logged out") }
        if !p.listening { return (.off, "Send only") }
        if !p.reachable { return (.off, "Unreachable") }
        if p.approvesMe { return (.approves, "Paired") }
        return (.notApproved, "Unconfirmed")
    }

    var body: some View {
        if removed {
            header(icons: false)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture { Task { await model.tapGreyed() } }
                .opacity(0.6)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
        } else {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    // a tap copies this device's ID
                    header(icons: true)
                        .contentShape(Rectangle())
                        .onTapGesture { if greyed { Task { await model.tapGreyed() } } else { model.copyDeviceId(p.id.raw) } }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(greyed ? [] : AccessibilityTraits.isButton)
                        .accessibilityHint(greyed ? "" : "Copies the device ID")
                    PeerPendingLines(p: p)
                }
                // Full width so the status icons in the header sit just left of the menu button.
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu { PeerMenuItems(p: p, model: model, confirmRemove: $confirmRemove, confirmDelete: $confirmDelete) } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More actions")
                .accessibilityIdentifier("peerMenu:" + label)
            }
            .padding(.vertical, 4)
            .confirmationDialog(S.removeConfirm(label), isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { Task { await model.remove(p) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(S.deleteMissingTitle(label), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await model.localDelete(p) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(S.deleteMissingMessage(label))
            }
        }
    }

    /// Status icons for the device settings, in the device menu order: on when effectively on.
    private var statusIcons: some View {
        let content = model.boolSetting(SettingKey.showContent, true) && p.showContent
        let lock = content && model.boolSetting(SettingKey.lockShow, true) && p.lockShow
        let send = !p.hidden
        return HStack(spacing: 3) {
            statusIcon("paperplane", send)
            statusIcon("bell", content)
            statusIcon("lock", lock)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(S.peerStatusIcons(sendScreen: send, content: content, lockScreen: lock))
    }

    private func statusIcon(_ name: String, _ on: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: statusGlyph))
            .frame(width: statusFrame, height: statusFrame)
            .foregroundStyle(Color.primary)
            .opacity(on ? 1 : 0.3)
            .accessibilityHidden(true)
    }

    private func header(icons: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(platformSymbol(p.platform))
                .opacity(greyed ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 2) {
                // the card shows the ID, so the name never carries it
                Text(removed ? PeerLabel.label(p) + " (removed)" : PeerLabel.label(p))
                    .font(.body)
                    .foregroundColor(greyed ? .secondaryText : .primary)
                Text(PeerLabel.platformName(p.platform))
                    .font(.subheadline)
                    .foregroundColor(.secondaryText)
                Text("ID: " + Ids.deviceId(p.id.raw))
                    .font(.subheadline)
                    .foregroundColor(.secondaryText)
                if let c = p.created {
                    Text("Added: " + PeerLabel.addedDate(c))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // The status icons sit at the right end of the status line; on their own line
                // under it only when they do not fit there.
                if icons {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            StatusLine(kind: status.kind, text: status.text)
                            Spacer(minLength: 0)
                            statusIcons
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            StatusLine(kind: status.kind, text: status.text)
                            statusIcons
                        }
                    }
                } else {
                    StatusLine(kind: status.kind, text: status.text)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}

/// The device menu items, shared by the device row and the pairing card.
struct PeerMenuItems: View {
    let p: Peer
    let model: AppModel
    @Binding var confirmRemove: Bool
    @Binding var confirmDelete: Bool

    var body: some View {
        Toggle("Show device on Send screen", isOn: Binding(
            get: { !p.hidden },
            set: { model.setHidden(p, !$0) }
        ))
        // Per-device switches follow the global ones: disabled and shown off while a global one is off.
        Toggle(S.peerShowContentSwitch, isOn: Binding(
            get: { model.boolSetting(SettingKey.showContent, true) && p.showContent },
            set: { model.setPeerSwitches(p, showContent: $0) }
        ))
        .disabled(!model.boolSetting(SettingKey.showContent, true))
        Toggle(S.peerLockScreenSwitch, isOn: Binding(
            get: { model.boolSetting(SettingKey.showContent, true) && model.boolSetting(SettingKey.lockShow, true) && p.showContent && p.lockShow },
            set: { model.setPeerSwitches(p, lockShow: $0) }
        ))
        .disabled(!model.boolSetting(SettingKey.lockShow, true) || !model.boolSetting(SettingKey.showContent, true) || !p.showContent)
        Divider()
        if p.missing {
            Button("Delete") { confirmDelete = true }
        }
        Button("Remove device from account", role: .destructive) { confirmRemove = true }
            .disabled(model.busy.contains("remove:" + p.id.text))
    }
}
