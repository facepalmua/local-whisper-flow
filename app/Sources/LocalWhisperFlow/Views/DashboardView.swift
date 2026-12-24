import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var orch: Orchestrator
    @ObservedObject var settings = Settings.shared

    private var selection: Binding<Int> {
        Binding(get: { orch.dashboardTab }, set: { orch.dashboardTab = $0 })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(Tab.all, id: \.id) { Label($0.title, systemImage: $0.icon).font(Theme.round(14, .semibold)).padding(.vertical, 3).tag($0.id) }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
            .safeAreaInset(edge: .top, spacing: 0) { sidebarHeader }
        } detail: {
            Group {
                switch orch.dashboardTab {
                case Tab.practice: LearnView()
                case Tab.progress: PlanView()
                case Tab.history: HistoryTab()
                case Tab.lists: ListsView()
                case Tab.settings: SettingsTab()
                default: TodayView()
                }
            }
            .navigationTitle(Tab.all.first { $0.id == orch.dashboardTab }?.title ?? "Today")
        }
        .tint(Theme.accent)
        .environment(\.font, .system(size: Theme.baseSize))
        .groupBoxStyle(LWFCardStyle())
        .buttonBorderShape(.capsule)
        .preferredColorScheme(settings.appearance == "system" ? nil : settings.appearance == "dark" ? .dark : .light)
        .frame(minWidth: 880, minHeight: 580)
    }

    /// Branded header at the top of the sidebar with a live status line.
    private var sidebarHeader: some View {
        HStack(spacing: 10) {
            Mascot(mood: orch.status == .recording ? .listening : .calm, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Whisper Flow").font(.system(size: 13, weight: .semibold))
                Text(orch.serversReady ? "Ready" : "Starting…")
                    .font(.system(size: 11))
                    .foregroundStyle(orch.status == .recording ? Theme.recording : .secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

// MARK: - History

struct HistoryTab: View {
    @EnvironmentObject var orch: Orchestrator
    @State private var selection: HistoryEntry.ID?

    var body: some View {
        NavigationSplitView {
            List(orch.entries, selection: $selection) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text((entry.cleanedText ?? entry.rawText).prefix(64))
                        .lineLimit(1)
                        .font(.body)
                    HStack(spacing: 6) {
                        Text(entry.date, style: .time)
                        Text(entry.date, style: .date)
                        if let app = entry.appName {
                            Text("→ \(app)")
                        }
                        if let fb = CoachService.decode(entry.coachJSON) {
                            let n = fb.grammar.count + fb.word_choice.count
                            if n > 0 {
                                Text("\(n)⚠")
                                    .foregroundStyle(.orange)
                            } else {
                                Image(systemName: "checkmark.circle")
                                    .foregroundStyle(Theme.good)
                            }
                        }
                    }
                    .font(Theme.scaled(13))
                    .foregroundStyle(Theme.textMuted)
                }
                .tag(entry.id)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300)
            .overlay {
                if orch.entries.isEmpty {
                    ContentUnavailableView(
                        "No dictations yet",
                        systemImage: "mic",
                        description: Text("Hold Right ⌥ (option) in any app and speak.")
                    )
                }
            }
        } detail: {
            if let id = selection, let entry = orch.entries.first(where: { $0.id == id }) {
                EntryDetailView(entry: entry)
            } else {
                Text("Select a dictation")
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }
}

struct EntryDetailView: View {
    @EnvironmentObject var orch: Orchestrator
    let entry: HistoryEntry
    @State private var savedListMessage: String?

    var feedback: CoachService.Feedback? { CoachService.decode(entry.coachJSON) }

    /// The RAW transcript with every coach-found mistake marked in red —
    /// "see the mistakes I make" at a glance.
    var highlightedRaw: AttributedString {
        var text = AttributedString(entry.rawText)
        guard let fb = feedback else { return text }
        let quotes = fb.grammar.map(\.quote) + fb.word_choice.map(\.quote)
        for quote in quotes {
            var searchStart = text.startIndex
            while let range = text[searchStart...].range(of: quote, options: .caseInsensitive) {
                text[range].foregroundColor = Theme.bad
                text[range].underlineStyle = .single
                searchStart = range.upperBound
            }
        }
        return text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Group {
                    labeled("What you said (mistakes highlighted)") {
                        Text(highlightedRaw).textSelection(.enabled)
                    }
                    if let cleaned = entry.cleanedText {
                        labeled("Cleaned") {
                            Text(cleaned).textSelection(.enabled)
                        }
                    }
                }
                TeachWordRow()

                HStack(spacing: 12) {
                    statChip("STT", String(format: "%.2fs", entry.sttSeconds))
                    if entry.llmSeconds > 0 {
                        statChip("Cleanup", String(format: "%.2fs", entry.llmSeconds))
                    }
                    if let app = entry.appName { statChip("App", app) }
                }

                Divider()

                if let fb = feedback {
                    CoachFeedbackView(feedback: fb)
                } else {
                    HStack {
                        Text("No coach feedback yet.")
                            .foregroundStyle(Theme.textMuted)
                        Button("Analyze my English") {
                            orch.runCoach(id: entry.id, transcript: entry.rawText)
                        }
                    }
                }

                if let pron = PronunciationService.decode(entry.pronJSON) {
                    PronunciationView(analysis: pron)
                } else if entry.audioPath != nil && PronunciationService.isAvailable {
                    HStack {
                        if orch.pronInFlight.contains(entry.id) {
                            ProgressView().controlSize(.small)
                            Text("Analyzing pronunciation (30–60s)…")
                                .font(Theme.scaled(13))
                                .foregroundStyle(Theme.textMuted)
                        } else {
                            Button {
                                orch.runPronunciation(entry: entry)
                            } label: {
                                Label("Analyze my pronunciation", systemImage: "waveform.badge.mic")
                            }
                        }
                    }
                }

                Spacer()
                HStack {
                    Button {
                        Task {
                            let parsed = await ListParser.parse(entry.cleanedText ?? entry.rawText)
                            guard !parsed.items.isEmpty, let store = orch.listStore else {
                                savedListMessage = "No list items found."; return
                            }
                            let name = parsed.name ?? "List"
                            let id = store.createList(name: name)
                            store.addItems(listID: id, parsed.items.map { ($0.text, $0.note) })
                            savedListMessage = "✓ Saved \(parsed.items.count) to “\(name)”"
                            orch.dashboardTab = Tab.lists
                        }
                    } label: {
                        Label("Save as list", systemImage: "list.bullet.rectangle")
                    }
                    if let msg = savedListMessage {
                        Text(msg).font(Theme.scaled(13)).foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        orch.history?.delete(id: entry.id)
                        orch.refreshHistory()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.canvas)
    }

    func labeled(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textMuted)
                .kerning(0.5)
            content()
                .font(Theme.scaled(14))
                .lwfSurface()
        }
    }

    func statChip(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Theme.textMuted)
            Text(value).fontWeight(.medium)
        }
        .font(Theme.scaled(13))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Theme.accent.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.18)))
    }
}

/// Correct a misheard name once; the app fixes it from then on.
struct TeachWordRow: View {
    @State private var heard = ""
    @State private var correct = ""
    @State private var saved: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Heard a name wrong? Teach it once.").font(Theme.round(14)).foregroundStyle(Theme.text)
            HStack {
                TextField("It wrote", text: $heard).frame(maxWidth: 170)
                Image(systemName: "arrow.right").foregroundStyle(Theme.textMuted)
                TextField("I said", text: $correct).frame(maxWidth: 170)
                Button("Teach") {
                    Settings.shared.glossary.teach(heard: heard, correct: correct)
                    saved = "“\(heard)” will now become “\(correct)”."
                    heard = ""; correct = ""
                }
                .disabled(heard.trimmingCharacters(in: .whitespaces).isEmpty || correct.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            if let saved { Text(saved).font(Theme.scaled(13)).foregroundStyle(Theme.good) }
        }
    }
}

/// "Here's what you said wrong and why" — the language-learning panel.
struct CoachFeedbackView: View {
    let feedback: CoachService.Feedback

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("English Coach", systemImage: "graduationcap.fill")
                .font(.headline)
                .foregroundStyle(.teal)

            if feedback.grammar.isEmpty && feedback.word_choice.isEmpty {
                Text("No mistakes found — nice work! 🎉")
            }

            if !feedback.grammar.isEmpty {
                Text("GRAMMAR").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                ForEach(feedback.grammar, id: \.self) { item in
                    correctionRow(wrong: item.quote, right: item.correction, why: item.explanation)
                }
            }

            if !feedback.word_choice.isEmpty {
                Text("WORD CHOICE").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                ForEach(feedback.word_choice, id: \.self) { item in
                    correctionRow(wrong: item.quote, right: item.better, why: item.explanation)
                }
            }

            if let praise = feedback.praise, !praise.isEmpty {
                Text(praise)
                    .italic()
                    .foregroundStyle(Theme.textMuted)
                    .padding(.top, 4)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.teal.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    func correctionRow(wrong: String, right: String, why: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(wrong).strikethrough().foregroundStyle(Theme.bad)
                Image(systemName: "arrow.right").font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                Text(right).fontWeight(.semibold).foregroundStyle(Theme.good)
            }
            Text(why).font(.callout).foregroundStyle(Theme.textMuted)
        }
        .padding(.vertical, 3)
    }
}

/// Phoneme-level pronunciation panel.
struct PronunciationView: View {
    let analysis: PronunciationService.Analysis

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Pronunciation", systemImage: "waveform.badge.mic")
                    .font(.headline)
                    .foregroundStyle(.indigo)
                Spacer()
                Text("\(analysis.overall)/100")
                    .font(.headline)
                    .foregroundStyle(analysis.overall >= 80 ? .green : analysis.overall >= 65 ? .orange : .red)
            }
            if !analysis.words.isEmpty {
                ForEach(analysis.words, id: \.self) { w in
                    HStack(spacing: 8) {
                        Text(w.word).fontWeight(.medium)
                        Text("/\(w.expected)/").font(.callout).foregroundStyle(Theme.textMuted)
                        Spacer()
                        Text("\(w.score)%")
                            .font(Theme.scaled(13))
                            .foregroundStyle(w.score < 50 ? .red : .orange)
                    }
                }
            }
            if let tips = analysis.tips {
                Text(tips)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Text("Scores are approximate — they measure how clearly an acoustic model recognized each word.")
                .font(Theme.scaled(12))
                .foregroundStyle(Theme.textMuted)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.indigo.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Settings

struct SettingsTab: View {
    @EnvironmentObject var orch: Orchestrator
    @ObservedObject var settings = Settings.shared
    @State private var availableLLMs: [String] = []
    @State private var restarting = false
    @State private var newAppName = ""
    @State private var newReplaceKey = ""
    @State private var newSnippetKey = ""
    @State private var connectMessage: String?

    var body: some View {
        Form {
            Section("Lesson engine (learning intelligence)") {
                Picker("Engine", selection: $settings.learningEngine) {
                    Text("Claude, my subscription").tag("claude")
                    Text("Local (Ollama) — fully offline").tag("ollama")
                }
                HStack {
                    Button("Connect & test Claude") {
                        connectMessage = "Testing…"
                        Task.detached {
                            let version = ClaudeCodeEngine.version()
                            do {
                                let out = try await ClaudeCodeEngine().complete(
                                    system: "Reply with exactly what is asked.",
                                    user: "Reply with exactly: OK")
                                let ok = out.contains("OK")
                                await MainActor.run {
                                    if ok {
                                        connectMessage = "✓ Connected — \(version ?? "Claude Code") via your subscription"
                                        settings.learningEngine = "claude"
                                    } else {
                                        connectMessage = "Unexpected reply — try again"
                                    }
                                }
                            } catch {
                                await MainActor.run {
                                    connectMessage = "✗ \(error.localizedDescription) — open Terminal, run `claude`, and log in once."
                                }
                            }
                        }
                    }
                    if let msg = connectMessage {
                        Text(msg).font(Theme.scaled(13))
                            .foregroundStyle(msg.hasPrefix("✓") ? .green : .orange)
                    }
                }
                Text("Claude engine sends your mistakes and transcript snippets to Anthropic for analysis and uses your Claude Max plan (never an API key). Dictation itself always stays on this Mac.")
                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
            }

            Section("Speed and typing") {
                Picker("Cleanup", selection: $settings.speed) {
                    Text("Instant: tidy up without a model").tag("instant")
                    Text("Balanced: correct the text if it's quick").tag("balanced")
                    Text("Polished: always wait for the model").tag("polished")
                }
                Toggle("Type while I'm still speaking", isOn: $settings.liveTyping)
                Text("Words appear at your cursor about 2 seconds after you say them and are corrected when you release the key. Don't click or type until then.")
                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                if let w = orch.history?.medianWait() {
                    LabeledContent("Typical wait after you stop", value: String(format: "%.1f s", w))
                }
            }

            GlossarySection()

            Section("Appearance") {
                Picker("Theme", selection: $settings.appearance) {
                    Text("Match Mac").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                Picker("Daily goal", selection: $settings.dailyGoal) {
                    Text("15 XP: one lesson").tag(15)
                    Text("30 XP: two lessons").tag(30)
                    Text("45 XP: three lessons").tag(45)
                }
                Picker("Text size", selection: $settings.uiScale) {
                    Text("Comfortable").tag(1.0)
                    Text("Large").tag(1.15)
                    Text("Extra large").tag(1.3)
                }
                .pickerStyle(.segmented)
            }

            Section("Speech to text (local whisper-server)") {
                Picker("Whisper model", selection: $settings.whisperModel) {
                    Text("base.en — fastest").tag("base")
                    Text("small.en — fast").tag("small")
                    Text("large-v3-turbo — best for accents (recommended)").tag("large-v3-turbo")
                }
                .onChange(of: settings.whisperModel) { restartServer() }
                Picker("Language", selection: $settings.language) {
                    Text("English").tag("en")
                    Text("Auto-detect (multilingual)").tag("auto")
                    Text("Українська").tag("uk")
                }
                .onChange(of: settings.language) { restartServer() }
                if restarting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Restarting whisper-server…").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                    }
                }
                LabeledContent("Models folder", value: settings.modelsDir.path)
            }

            Section("Cleanup + coach (local Ollama)") {
                Picker("LLM model", selection: $settings.ollamaModel) {
                    ForEach(availableLLMs.isEmpty ? [settings.ollamaModel] : availableLLMs, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                Toggle("Clean up transcripts (remove filler, fix grammar)", isOn: $settings.cleanupEnabled)
                Toggle("Smart lists (format dictated lists as bullets)", isOn: $settings.smartLists)
                Toggle("Skip cleanup for very short phrases (faster)", isOn: $settings.fastShortDictation)
                    .disabled(!settings.cleanupEnabled)
                Toggle("English coach (analyze my mistakes after each dictation)", isOn: $settings.coachEnabled)
                Toggle("Real-time coach nudges", isOn: $settings.nudgeEnabled)
                    .disabled(!settings.coachEnabled)
                Text("Flash the top correction in the overlay after you dictate (English only).")
                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                TextField("Quiz focus topics", text: $settings.focusTopics)
            }

            Section("My writing style") {
                MicField(title: "Personal style guide (always applied)", text: $settings.styleGuide)
                    .lineLimit(2...5)
                Text("Example: \"short sentences, no exclamation marks, prefer 'Hi' over 'Hello'\"")
                    .font(Theme.scaled(13))
                    .foregroundStyle(Theme.textMuted)
            }

            Section("Per-app tone") {
                ForEach(settings.appStyles.keys.sorted(), id: \.self) { app in
                    HStack {
                        Text(app).frame(width: 110, alignment: .leading)
                        TextField("style", text: Binding(
                            get: { settings.appStyles[app] ?? "" },
                            set: { settings.appStyles[app] = $0 }
                        ))
                        Button {
                            settings.appStyles.removeValue(forKey: app)
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("App name (e.g. Slack)", text: $newAppName)
                        .frame(width: 160)
                    Button("Add app rule") {
                        let name = newAppName.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty else { return }
                        settings.appStyles[name] = "professional and friendly"
                        newAppName = ""
                    }
                }
                Text("When you dictate into a matching app, the cleanup adapts its tone automatically.")
                    .font(Theme.scaled(13))
                    .foregroundStyle(Theme.textMuted)
            }

            Section("Text substitutions") {
                Toggle("Spoken formatting commands", isOn: $settings.spokenFormatting)
                Text("Say \"new line\", \"new paragraph\", or \"bullet point\" to add structure.")
                    .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)

                Text("Replacements (fix mis-hearings)").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                ForEach(settings.replacements.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).frame(width: 110, alignment: .leading)
                        Image(systemName: "arrow.right").font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                        TextField("replacement", text: Binding(
                            get: { settings.replacements[key] ?? "" },
                            set: { settings.replacements[key] = $0 }))
                        Button { settings.replacements.removeValue(forKey: key) } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Heard as (e.g. Alamo)", text: $newReplaceKey).frame(width: 160)
                    Button("Add replacement") {
                        let k = newReplaceKey.trimmingCharacters(in: .whitespaces)
                        guard !k.isEmpty else { return }
                        settings.replacements[k] = ""
                        newReplaceKey = ""
                    }
                }

                Text("Snippets (expand phrases)").font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
                ForEach(settings.snippets.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).frame(width: 110, alignment: .leading)
                        Image(systemName: "arrow.right").font(Theme.scaled(12)).foregroundStyle(Theme.textMuted)
                        TextField("expansion", text: Binding(
                            get: { settings.snippets[key] ?? "" },
                            set: { settings.snippets[key] = $0 }))
                        Button { settings.snippets.removeValue(forKey: key) } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Trigger (e.g. my email)", text: $newSnippetKey).frame(width: 160)
                    Button("Add snippet") {
                        let k = newSnippetKey.trimmingCharacters(in: .whitespaces)
                        guard !k.isEmpty else { return }
                        settings.snippets[k] = ""
                        newSnippetKey = ""
                    }
                }
            }

            Section("Hotkey") {
                Picker("Trigger", selection: $settings.hotkeyMode) {
                    Text("Hold Right ⌥ or Right ⌃").tag("rightOption")
                    Text("Press ⇧+⇪ (Shift+Caps Lock) to start/stop").tag("shiftCapsLock")
                    Text("All of them").tag("both")
                }
                Text("Hands-free: double-tap Right ⌥ or ⌃, talk, then tap once to stop. Hold keys: keep pressed while speaking, release to insert. ⇧+⇪ toggle: press once to start, again to stop (Caps Lock state is auto-reset).")
                    .font(Theme.scaled(13))
                    .foregroundStyle(Theme.textMuted)
                Text("COMMAND MODE: hold Right ⌃ + Shift (⌃ᴿ+⇧), speak an instruction (\"make this more formal\", \"translate to English\"). It transforms the selected text — or writes new text if nothing is selected.")
                    .font(Theme.scaled(13))
                    .foregroundStyle(.teal)
            }

            Section("Practice reminders") {
                Toggle("Push me to practice (shows a reminder window)", isOn: $settings.practiceRemindersEnabled)
                Picker("Remind me every", selection: $settings.practiceReminderHours) {
                    Text("1 hour").tag(1.0)
                    Text("2 hours").tag(2.0)
                    Text("4 hours").tag(4.0)
                    Text("Once a day").tag(24.0)
                }
                .disabled(!settings.practiceRemindersEnabled)
            }

            Section("Permissions") {
                LabeledContent("Accessibility (text insertion)",
                               value: TextInjector.hasAccessibilityPermission ? "✓ granted" : "✗ missing")
                if !TextInjector.hasAccessibilityPermission {
                    Button("Grant Accessibility permission…") {
                        TextInjector.requestAccessibilityPermission()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task {
            availableLLMs = (try? await OllamaClient().listModels()) ?? []
        }
    }

    private func restartServer() {
        restarting = true
        Task {
            _ = await orch.servers.restartWhisper(
                modelPath: settings.whisperModelPath, prompt: settings.customVocabulary)
            restarting = false
        }
    }
}

/// Names the app must spell right, with the ways it usually mishears them.
struct GlossarySection: View {
    @ObservedObject var settings = Settings.shared
    @State private var newTerm = ""

    var body: some View {
        Section("Names it must get right") {
            ForEach(settings.glossary.terms) { t in
                HStack {
                    Text(t.term).fontWeight(.medium).frame(width: 150, alignment: .leading)
                    TextField("Also heard as", text: Binding(
                        get: { t.heardAs.joined(separator: ", ") },
                        set: { v in
                            guard let i = settings.glossary.terms.firstIndex(where: { $0.term == t.term }) else { return }
                            settings.glossary.terms[i].heardAs = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }), prompt: Text("also heard as, with commas"))
                        .labelsHidden()
                    Button { settings.glossary.terms.removeAll { $0.term == t.term } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).accessibilityLabel("Remove \(t.term)")
                }
            }
            HStack {
                TextField("New name", text: $newTerm, prompt: Text("a client, a tool, a person")).labelsHidden().onSubmit(add)
                Button("Add name", action: add)
            }
            Text("Sound-alikes are fixed automatically. Changes apply to your next sentence.")
                .font(Theme.scaled(13)).foregroundStyle(Theme.textMuted)
        }
    }

    private func add() {
        let n = newTerm.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !settings.glossary.terms.contains(where: { $0.term.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        settings.glossary.terms.append(GlossaryTerm(term: n))
        newTerm = ""
    }
}
