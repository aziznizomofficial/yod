import SwiftUI
import YodCore

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var anki: Anki_Config_Preferences?
    @State private var saved: Anki_Config_Preferences?
    /// A switch is on only when it really has an effect. While iOS asks for permission, it stays where it was put.
    @State private var allowed = Reminders.Permission()
    @State private var wanted: (reminder: Bool?, badge: Bool?)
    @Environment(\.scenePhase) private var scenePhase
    @State private var picksFile = false
    @State private var exports = false

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                Section { NavigationLink { AccountView(isSheet: false) } label: { AccountLabel() } }
                Section("Studying") {
                    Stepper(value: $settings.dailyGoal, in: 5...1000, step: 5) { LabeledContent("Daily goal", value: "\(settings.dailyGoal) answers") }
                    if anki != nil { NavigationLink("Answers and gestures") { GestureSettings(anki: preferences) } }
                    NavigationLink("Card look") { CardLookSettings() }
                    NavigationLink("Sound and speech") { SoundSettings() }
                    if anki != nil {
                        NavigationLink("Day and card order") { SchedulingSettings(anki: preferences) }
                        NavigationLink("Writing and search") { WritingSettings(anki: preferences) }
                    }
                }
                Section("Reminders") {
                    Toggle("Remind me every day", isOn: Binding(get: { wanted.reminder ?? (settings.remind && allowed.toRemind) }, set: { remind($0) }))
                    if settings.remind, allowed.toRemind {
                        DatePicker("Time", selection: Binding(
                            get: { Calendar.current.date(bySettingHour: settings.reminderMinutes / 60, minute: settings.reminderMinutes % 60, second: 0, of: .now) ?? .now },
                            set: { settings.reminderMinutes = Calendar.current.component(.hour, from: $0) * 60 + Calendar.current.component(.minute, from: $0) }), displayedComponents: .hourAndMinute)
                    }
                    Toggle("Show due cards on the app icon", isOn: Binding(get: { wanted.badge ?? (settings.badge && allowed.toCount) }, set: { badge($0) }))
                }
                Section("Collection") {
                    NavigationLink("Note types") { NotetypesView() }
                    NavigationLink("Tags") { TagsView() }
                    NavigationLink("Backups") { BackupsView() }
                    NavigationLink("Check and clean") { MaintenanceView() }
                    Button("Import a file") { picksFile = true }
                    Button("Export") { exports = true }
                }
                Section {
                    Picker("Appearance", selection: $settings.appearance) {
                        Text("Automatic").tag(Settings.Appearance.system)
                        Text("Light").tag(Settings.Appearance.light)
                        Text("Dark").tag(Settings.Appearance.dark)
                    }
                    Toggle("Vibration", isOn: $settings.haptics)
                    Toggle("Celebrate reaching my goal", isOn: $settings.celebrate)
                }
                Section { NavigationLink("About Yod") { AboutView() } }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .sheet(isPresented: $exports) { ExportView(deck: nil) }
            .fileImporter(isPresented: $picksFile, allowedContentTypes: DiscoverView.fileTypes) { result in
                switch result {
                case .failure(let error): app.show(error)
                case .success(let url):
                    dismiss()
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        app.importing = .init(files: [url])
                    }
                }
            }
        }
        .task {
            anki = try? await app.engine.perform { try $0.getPreferences() }
            saved = anki
        }
        .task(id: scenePhase) { allowed = await Reminders.permission() } // again after a visit to iOS's own Settings
        .onChange(of: settings.reminderMinutes) { plan() }
        .onDisappear { plan() }
    }

    /// Anki's own preferences sync to other devices, so each change is written to the collection.
    private var preferences: Binding<Anki_Config_Preferences> {
        Binding(get: { anki ?? .init() }, set: { new in
            anki = new
            guard new != saved else { return }
            saved = new
            Task { await app.change { _ = try $0.setPreferences(new) } }
        })
    }

    private func plan() { Task { await Reminders.schedule(from: app.snapshot, settings: app.settings) } }

    private func remind(_ on: Bool) {
        wanted.reminder = on
        Task {
            defer { wanted.reminder = nil }
            if on { guard await isAllowed(\.toRemind) else { return } }
            app.settings.remind = on
            plan()
        }
    }

    private func badge(_ on: Bool) {
        wanted.badge = on
        Task {
            defer { wanted.badge = nil }
            if on { guard await isAllowed(\.toCount) else { return } }
            app.settings.badge = on
            await app.refresh()
        }
    }

    private func isAllowed(_ what: KeyPath<Reminders.Permission, Bool>) async -> Bool {
        allowed = await Reminders.askPermission()
        if allowed[keyPath: what] { return true }
        UIAlertController("Notifications are off", "iOS does not let Yod send any. You can change that in the Settings app.", cancel: "Not now", actions: [("Open Settings", {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
        })]).showWhenPossible()
        return false
    }
}

private struct AccountLabel: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: app.sync.account == nil ? "person.crop.circle.badge.plus" : "person.crop.circle.fill").font(.system(size: 36)).foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.sync.account?.username ?? "Sign in to AnkiWeb").font(.headline).lineLimit(2)
                Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
    private var status: String {
        guard app.sync.account != nil else { return "Free. Keeps every device in step." }
        return switch app.sync.state {
        case .syncing(let text): text
        case .failed(let text): text
        case .question: "Waiting for your answer"
        case .idle: app.sync.lastSync.map { "Synced \($0.formatted(.relative(presentation: .named)))" } ?? "Not synced yet"
        }
    }
}

// MARK: - Studying

private struct GestureSettings: View {
    @Binding var anki: Anki_Config_Preferences
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Picker("Answer buttons", selection: $settings.answerButtons) { ForEach(Settings.AnswerButtons.allCases) { Text($0.title).tag($0) } }
                Toggle("Show the next date on each button", isOn: $anki.reviewing.showIntervalsOnButtons)
                Toggle("Show how many cards are left", isOn: $anki.reviewing.showRemainingDueCounts)
            }
            Section {
                Toggle("Swipe to answer", isOn: $settings.swipeToGrade)
                if settings.swipeToGrade {
                    gesture("Swipe left", $settings.swipeLeft)
                    gesture("Swipe right", $settings.swipeRight)
                }
            } footer: { Text("Swipe once the answer is showing. Tapping the card always shows the answer.") }
            Toggle("Keep the screen on while studying", isOn: $settings.keepAwake)
        }
        .navigationTitle("Answers and gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func gesture(_ title: String, _ value: Binding<Settings.Gesture>) -> some View {
        Picker(title, selection: value) { ForEach(Settings.Gesture.allCases) { Text($0.title).tag($0) } }
    }
}

private struct CardLookSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @State private var page: CardPage?

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                ZStack {
                    page?.background ?? app.paper
                    if let page { CardWebView(page: page).allowsHitTesting(false) }
                }
                .frame(height: 320)
                .listRowInsets(EdgeInsets())
                .accessibilityHidden(true)
            }
            Section {
                LabeledContent("Size", value: settings.cardScale.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $settings.cardScale, in: 0.6...2.4, step: 0.05) { Text("Size") } minimumValueLabel: { Text("A").font(.footnote) } maximumValueLabel: { Text("A").font(.title2) }
                Toggle("Centre short cards", isOn: $settings.centerCards)
            }
            Section { Toggle("Nicer look for plain cards", isOn: $settings.refineCards) } footer: {
                Text("A new card in Anki is small black text on a white page. Where its author left it like that, Yod shows larger text and softer colours. Pages with a look of their own stay as they are, and nothing changes in Anki.")
            }
        }
        .navigationTitle("Card look")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            page = CardPage(engine: app.engine, media: app.files.media)
            setUp()
            await show()
        }
        .onChange(of: settings.cardScale) { setUp() }
        .onChange(of: settings.centerCards) { setUp() }
        .onChange(of: settings.refineCards) { Task { setUp(); await show() } }
    }
    private func setUp() { page?.configure(night: scheme == .dark, settings: app.settings) }

    /// One of your own cards says more than an example.
    private func show() async {
        let card = try? await app.engine.perform { engine in
            try engine.searchCards("deck:current", column: "cardDue").first.map { try CardRenderer.render(engine, card: engine.getCard(.init($0))) }
        }
        if let page, let card = card ?? nil { page.showQuestion(card); page.showAnswer(CardRenderer.answerHTML(app.engine, card, typed: nil), of: card) }
    }
}

private struct SoundSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section { Toggle("Play sound in silent mode", isOn: $settings.playInSilentMode) }
            Section {
                Toggle("Read aloud cards that have no sound", isOn: $settings.readAloud)
                LabeledContent("Speed", value: settings.speechRate.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $settings.speechRate, in: 0.5...1.3, step: 0.05) { Text("Speed") } minimumValueLabel: { Image(systemName: "tortoise") } maximumValueLabel: { Image(systemName: "hare") }
            } footer: { Text("Uses the iPhone's own voices and works offline. Better voices: the Settings app, Accessibility, Read & Speak, Voices.") }
        }
        .navigationTitle("Sound and speech")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Preferences that Anki keeps in the collection and shares between devices.
private struct SchedulingSettings: View {
    @Binding var anki: Anki_Config_Preferences

    var body: some View {
        Form {
            Section {
                Picker("The next day starts at", selection: $anki.scheduling.rollover) { ForEach(UInt32(0)..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) } }
                NumberRow("Show learning cards early", value: Binding(get: { anki.scheduling.learnAheadSecs / 60 }, set: { anki.scheduling.learnAheadSecs = $0 * 60 }), in: 0...999, unit: "minutes")
            } footer: { Text("When nothing else is left, a card you are learning comes back this much before its time.") }
            Section {
                Picker("New cards", selection: $anki.scheduling.newReviewMix) {
                    Text("Mixed with reviews").tag(Anki_Config_Preferences.Scheduling.NewReviewMix.distribute)
                    Text("After reviews").tag(Anki_Config_Preferences.Scheduling.NewReviewMix.reviewsFirst)
                    Text("Before reviews").tag(Anki_Config_Preferences.Scheduling.NewReviewMix.newFirst)
                }
            } footer: { Text("Each deck's options decide its own order when they say something else.") }
        }
        .navigationTitle("Day and card order")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct WritingSettings: View {
    @Binding var anki: Anki_Config_Preferences

    var body: some View {
        Form {
            Section { Toggle("Paste without formatting", isOn: $anki.editing.pasteStripsFormatting) }
            Section { Toggle("Ignore accents when searching", isOn: $anki.editing.ignoreAccentsInSearch) } footer: { Text("Then “uber” also finds “über”.") }
        }
        .navigationTitle("Writing and search")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - About

private struct AboutView: View {
    @Environment(AppModel.self) private var app
    @State private var engineVersion = ""
    static let home = URL(string: "https://github.com/aziznizomofficial/yod")!

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image("Logo").resizable().frame(width: 84, height: 84).clipShape(.rect(cornerRadius: 20))
                    Text("Yod").font(.title.bold())
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").foregroundStyle(.secondary)
                    Text("From the Uzbek “yod olmoq”: to learn by heart.").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Text("Yod runs Anki's own open-source engine, so scheduling, search and sync work exactly as they do in Anki. It is an independent app: not made, endorsed or supported by Anki's makers.")
                Text("Free software under the GNU AGPL, version 3 or later. The source code of this exact app is public.")
            }
            if let end = Signature.expires {
                Section {
                    LabeledContent("This copy opens until", value: end.formatted(date: .abbreviated, time: .shortened))
                } footer: { Text("It was signed with a free Apple ID, which lasts seven days. Install it again before then. Your cards stay.") }
            }
            Section {
                Link("Source code", destination: Self.home)
                Link("Report a problem", destination: Self.home.appending(path: "issues"))
                Link("The GNU AGPL", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
                Link("The Anki manual", destination: URL(string: "https://docs.ankiweb.net")!)
            }
            Section("Built with") {
                credit("Anki", "Ankitects Pty Ltd and contributors. AGPL-3.0-or-later.", "https://github.com/ankitects/anki")
                credit("FSRS", "The scheduler, by Open Spaced Repetition. BSD-3-Clause.", "https://github.com/open-spaced-repetition/fsrs-rs")
                credit("MathJax", "Formulas. Apache-2.0.", "https://www.mathjax.org")
                credit("SwiftProtobuf", "Apple. Apache-2.0.", "https://github.com/apple/swift-protobuf")
                credit("Libraries inside Anki's engine", "The full list with their licences.", "https://github.com/ankitects/anki/blob/26.11/cargo/licenses.json")
                credit("Wiktionary, Wikimedia Commons, Tatoeba", "Meanings, recordings and example sentences. CC BY-SA and CC BY.", "https://en.wiktionary.org")
            }
        }
        .navigationTitle("About Yod")
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.openURL, OpenURLAction { Browser.open($0); return .handled })
    }

    private func credit(_ name: String, _ text: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            VStack(alignment: .leading, spacing: 2) { Text(name).foregroundStyle(Color.primary); Text(text).font(.footnote).foregroundStyle(Color.secondary) }
        }
    }
}
