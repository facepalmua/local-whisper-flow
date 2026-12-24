import SwiftUI

/// One lesson: an exercise at a time, instant marking, and every miss comes back
/// before the end. No hearts or lock-outs: a mistake costs nothing but a retry.
struct LessonPlayer: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model = CourseModel.shared
    @StateObject private var voice = VoiceInput()
    let unit: CourseUnit
    let lesson: CourseLesson

    @State private var queue: [Exercise]
    @State private var index = 0
    @State private var typed = ""
    @State private var picked: String?
    @State private var built: [Int] = []
    @State private var bank: [String] = []
    @State private var heard: String?
    @State private var result: Bool?
    @State private var missed: Set<String> = []
    @State private var correctFirst = 0
    @State private var finished = false
    @FocusState private var typing: Bool

    init(unit: CourseUnit, lesson: CourseLesson, previewIndex: Int = 0, previewAnswer: String? = nil, previewDone: Bool = false) {
        self.unit = unit; self.lesson = lesson
        _queue = State(initialValue: lesson.exercises)
        _index = State(initialValue: previewIndex)
        _finished = State(initialValue: previewDone)
        _correctFirst = State(initialValue: previewDone ? lesson.exercises.count - 1 : 0)
        let e = lesson.exercises[previewIndex]
        _bank = State(initialValue: Self.bank(e))
        if let a = previewAnswer {
            _typed = State(initialValue: a); _picked = State(initialValue: a)
            _result = State(initialValue: AnswerCheck.isCorrect(a, for: e))
        }
    }

    private var e: Exercise { queue[index] }
    private var score: Int { Int((100 * Double(correctFirst) / Double(max(lesson.exercises.count, 1))).rounded()) }

    var body: some View {
        VStack(spacing: 0) {
            if finished { summary } else {
                topBar
                ScrollView { exercise.padding(.horizontal, 40).padding(.vertical, 22) }
                bottomBar
            }
        }
        .frame(width: 720, height: 600)
        .background(Theme.canvas)
        .onAppear(perform: begin)
        .onDisappear { voice.cancel(); Speaker.shared.stop() }
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.textMuted).padding(6).contentShape(Rectangle()) }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close lesson")
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(Theme.unit(unit.color).face)
                        .frame(width: max(14, g.size.width * CGFloat(index) / CGFloat(queue.count)))
                }
            }
            .frame(height: 14)
            .accessibilityElement().accessibilityLabel("Step \(index + 1) of \(queue.count)")
            Text("\(index + 1)/\(queue.count)").font(Theme.round(13)).foregroundStyle(Theme.textMuted)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 6)
        .animation(.spring(duration: 0.4), value: index)
    }

    private var exercise: some View {
        VStack(alignment: .leading, spacing: 22) {
            if index >= lesson.exercises.count {
                Label("One more try", systemImage: "arrow.counterclockwise").font(Theme.round(13)).foregroundStyle(Theme.sun)
            }
            Text(e.instruction).font(Theme.round(24, .heavy)).foregroundStyle(Theme.text)
            switch e.kind {
            case .choose:
                Text(e.prompt.replacingOccurrences(of: "___", with: picked ?? "______")).font(Theme.round(20, .medium)).foregroundStyle(Theme.text)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array((e.options ?? []).enumerated()), id: \.element) { i, o in
                        Button { picked = o } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").font(Theme.round(13)).foregroundStyle(Theme.textMuted)
                                Text(o)
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(TileButton(selected: picked == o))
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                    }
                }
                .disabled(result != nil)
            case .fix:
                bubble(e.prompt)
                answerField("Type the corrected sentence")
            case .listen:
                HStack(spacing: 14) {
                    Button { Speaker.shared.say(e.answer) } label: { Label("Play", systemImage: "speaker.wave.2.fill") }.buttonStyle(ChunkyButton())
                    Button { Speaker.shared.say(e.answer, slow: true) } label: { Label("Slower", systemImage: "tortoise.fill") }.buttonStyle(TileButton())
                }
                answerField("Type the sentence")
            case .build:
                buildArea
            case .speak:
                bubble(e.answer, listen: true)
                speakArea
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(index)
    }

    private func bubble(_ text: String, listen: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Mascot(mood: result == nil ? (voice.phase == .recording ? .listening : .calm) : result! ? .cheer : .oops,
                   size: 82, level: voice.level, color: Theme.unit(unit.color).face)
            HStack(spacing: 12) {
                if listen {
                    Button { Speaker.shared.say(text) } label: { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.accent).padding(4).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel("Listen")
                }
                Text(text).font(Theme.round(19, .medium)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 2))
        }
    }

    private func answerField(_ hint: String) -> some View {
        TextField(hint, text: $typed, axis: .vertical)
            .textFieldStyle(.plain).font(Theme.round(18, .medium)).lineLimit(2...4)
            .padding(16)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(typing ? Theme.accent : Theme.line, lineWidth: 2))
            .focused($typing).disabled(result != nil)
            .onSubmit { result == nil ? check() : advance() }
    }

    private var buildArea: some View {
        VStack(alignment: .leading, spacing: 20) {
            Flow {
                ForEach(built, id: \.self) { i in
                    Button(bank[i]) { built.removeAll { $0 == i } }.buttonStyle(TileButton(selected: true))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            .padding(14)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 2, dash: [7, 6])))
            Flow {
                ForEach(bank.indices, id: \.self) { i in
                    Button(bank[i]) { built.append(i) }.buttonStyle(TileButton())
                        .opacity(built.contains(i) ? 0.25 : 1).disabled(built.contains(i))
                }
            }
        }
        .disabled(result != nil)
    }

    private var speakArea: some View {
        VStack(spacing: 12) {
            Button {
                if voice.phase == .recording { Task { await checkSpeech() } } else { voice.start() }
            } label: {
                HStack(spacing: 12) {
                    switch voice.phase {
                    case .idle: Image(systemName: "mic.fill"); Text(heard == nil ? "Click and speak" : "Say it again")
                    case .recording: LevelBars(level: voice.level, color: .white, bars: 9); Text("Click when you finish")
                    case .thinking: ProgressView().controlSize(.small); Text("Checking…")
                    }
                }
            }
            .buttonStyle(ChunkyButton(face: Theme.unit(unit.color).face, edge: Theme.unit(unit.color).edge, wide: true))
            .disabled(voice.phase == .thinking || result != nil)
            if let h = heard { Text("I heard: “\(h)”").font(Theme.scaled(14)).foregroundStyle(Theme.textMuted) }
            if let p = voice.problem { Text(p).font(Theme.scaled(14)).foregroundStyle(Theme.bad) }
        }
        .frame(maxWidth: .infinity)
    }

    private var hasAnswer: Bool {
        switch e.kind {
        case .choose: picked != nil
        case .fix, .listen: !typed.trimmingCharacters(in: .whitespaces).isEmpty
        case .build: !built.isEmpty
        case .speak: false
        }
    }

    private var bottomBar: some View {
        HStack(alignment: .center, spacing: 16) {
            if let ok = result {
                Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 34)).foregroundStyle(ok ? Theme.good : Theme.bad)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ok ? "Correct" : "Correct answer:").font(Theme.round(17, .heavy)).foregroundStyle(ok ? Theme.good : Theme.bad)
                    if !ok { Text(e.sentence).font(Theme.round(16, .semibold)).foregroundStyle(Theme.text) }
                    Text(e.why).font(Theme.scaled(14)).foregroundStyle(Theme.text)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Continue", action: advance)
                    .buttonStyle(ChunkyButton(face: Theme.unit(ok ? "green" : "coral").face, edge: Theme.unit(ok ? "green" : "coral").edge))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(e.kind == .speak ? "Can't speak now" : "Skip") { mark(false, skipped: e.kind == .speak) }
                    .buttonStyle(.plain).font(Theme.round(14)).foregroundStyle(Theme.textMuted)
                Spacer()
                if e.kind != .speak {
                    Button("Check", action: check).buttonStyle(ChunkyButton(face: Theme.unit("green").face, edge: Theme.unit("green").edge))
                        .disabled(!hasAnswer).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 96)
        .background(result.map { $0 ? Theme.goodFill : Theme.badFill } ?? Theme.card)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1.5) }
    }

    private var summary: some View {
        VStack(spacing: 18) {
            Spacer()
            Mascot(mood: .cheer, size: 140, color: Theme.unit(unit.color).face)
            Text("Lesson complete").font(Theme.round(32, .heavy)).foregroundStyle(Theme.text)
            HStack(spacing: 14) {
                Pill(icon: "bolt.fill", text: "+\(CourseModel.xp(score: score)) XP")
                Pill(icon: "target", text: "\(score)% first try", tint: Theme.good)
                Pill(icon: "flame.fill", text: "\(max(model.streak, 1)) day\(model.streak > 1 ? "s" : "")", tint: Theme.unit("coral").face)
            }
            if !missed.isEmpty {
                Text("\(missed.count) sentence\(missed.count == 1 ? "" : "s") saved to your review cards.")
                    .font(Theme.scaled(14)).foregroundStyle(Theme.textMuted)
            }
            Spacer()
            Button("Continue") { dismiss() }.buttonStyle(ChunkyButton(wide: true)).keyboardShortcut(.defaultAction)
                .frame(width: 320).padding(.bottom, 34)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: flow

    private static func bank(_ e: Exercise) -> [String] {
        guard e.kind == .build else { return [] }
        let words = e.answer.trimmingCharacters(in: CharacterSet(charactersIn: ".?!")).components(separatedBy: " ") + (e.extra ?? [])
        // Stable shuffle: the same exercise always looks the same, and never starts solved.
        return words.enumerated().sorted { a, b in
            let ka = (a.offset * 7 + a.element.count * 13) % 11, kb = (b.offset * 7 + b.element.count * 13) % 11
            return ka == kb ? a.offset > b.offset : ka < kb
        }.map(\.element)
    }

    private func begin() {
        guard !finished, result == nil else { return }
        bank = Self.bank(e)
        typing = e.kind == .fix || e.kind == .listen
        if e.kind == .listen { Speaker.shared.say(e.answer) }
    }

    private func check() {
        guard result == nil, hasAnswer else { return }
        let given = switch e.kind {
        case .choose: picked ?? ""
        case .build: built.map { bank[$0] }.joined(separator: " ")
        default: typed
        }
        mark(AnswerCheck.isCorrect(given, for: e))
    }

    private func checkSpeech() async {
        guard let r = await voice.stop(prompt: "") else { return }
        heard = r.text
        if AnswerCheck.spokenScore(target: e.answer, heard: r.text) >= 85 { mark(true) }
        else { voice.problem = "Close. Listen once, then say the whole sentence again." }
    }

    private func mark(_ ok: Bool, skipped: Bool = false) {
        voice.cancel()
        if skipped {            // no microphone right now: not a mistake
            correctFirst += index < lesson.exercises.count ? 1 : 0
            advance()
            return
        }
        withAnimation(.spring(duration: 0.3)) { result = ok }
        typing = false
        if ok {
            if index < lesson.exercises.count { correctFirst += 1 }
            if e.kind != .speak { Speaker.shared.say(e.sentence) }
        } else {
            if missed.insert(e.id).inserted { model.remember(e, unit: unit) }
            queue.append(e)
        }
    }

    private func advance() {
        Speaker.shared.stop()
        if index + 1 >= queue.count {
            model.finish(lesson: lesson, score: score)
            withAnimation { finished = true }
            return
        }
        index += 1
        typed = ""; picked = nil; built = []; heard = nil; result = nil
        voice.problem = nil
        begin()
    }
}
