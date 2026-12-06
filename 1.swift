import SwiftUI
import UIKit
import Speech
import AVFoundation
import UserNotifications

struct Reminder: Identifiable, Codable {
    var id = UUID()
    var title: String
    var date: Date
}

@MainActor
final class JarvisViewModel: ObservableObject {
    @Published var command = ""
    @Published var response = "Good evening. J.A.R.V.I.S. systems are online."
    @Published var isListening = false
    @Published var reminders: [Reminder] = []
    @Published var status = "STANDBY"
    @Published var history: [String] = ["J.A.R.V.I.S. initialized."]

    private let synthesizer = AVSpeechSynthesizer()
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let storageKey = "jarvis.reminders.v1"

    init() { loadReminders() }

    func requestPermissions() {
        SFSpeechRecognizer.requestAuthorization { _ in }
        AVAudioApplication.requestRecordPermission { _ in }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func submit() {
        let input = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        history.insert("YOU  ›  \(input)", at: 0)
        command = ""
        process(input)
    }

    func process(_ raw: String) {
        let q = raw.lowercased()
        var answer = ""
        if q.contains("time") {
            answer = "The time is \(Date.now.formatted(date: .omitted, time: .shortened))."
        } else if q.contains("date") || q.contains("day is it") {
            answer = "Today is \(Date.now.formatted(date: .complete, time: .omitted))."
        } else if q.contains("status") || q.contains("systems") {
            answer = "All local systems are operational. Voice interface is ready."
        } else if q.hasPrefix("remember ") {
            let note = String(raw.dropFirst("remember ".count))
            UserDefaults.standard.set(note, forKey: "jarvis.lastNote")
            answer = "Saved to local memory: \(note)"
        } else if q.contains("what did i ask you to remember") || q.contains("last note") {
            answer = UserDefaults.standard.string(forKey: "jarvis.lastNote").map { "Your saved note is: \($0)" } ?? "There are no saved notes yet."
        } else if q.hasPrefix("remind me to ") {
            let title = String(raw.dropFirst("remind me to ".count))
            addReminder(title)
            answer = "Reminder saved: \(title). I’ll show it in your reminders panel."
        } else if q.contains("show reminders") || q.contains("my reminders") {
            answer = reminders.isEmpty ? "You have no saved reminders." : "You have \(reminders.count) saved reminder\(reminders.count == 1 ? "" : "s"). They’re listed on your dashboard."
        } else if q.contains("open youtube") {
            open("https://www.youtube.com")
            answer = "Opening YouTube."
        } else if q.contains("open google") || q.contains("search the web") {
            open("https://www.google.com")
            answer = "Opening Google."
        } else if q.contains("weather") {
            answer = "Live weather needs a weather service connection. This starter build is not connected to one yet."
        } else if q.contains("calendar") {
            answer = "Calendar integration is not connected in this starter build. Your iPhone Calendar remains available separately."
        } else if q.contains("who are you") || q.contains("your name") {
            answer = "I am J.A.R.V.I.S., your personal assistant interface. This starter edition runs local commands on this iPhone."
        } else if q.contains("hello") || q.contains("hey jarvis") {
            answer = "Hello. How may I assist?"
        } else {
            answer = "I can handle local commands like time, date, system status, saved notes, reminders, and opening Google or YouTube. For open-ended AI conversation, connect a private backend rather than placing an API key inside the app."
        }
        response = answer
        history.insert("J.A.R.V.I.S.  ›  \(answer)", at: 0)
        speak(answer)
    }

    func addReminder(_ title: String) {
        let item = Reminder(title: title, date: .now)
        reminders.insert(item, at: 0)
        saveReminders()
        let content = UNMutableNotificationContent()
        content.title = "J.A.R.V.I.S. reminder"
        content.body = title
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: trigger))
    }

    func deleteReminder(_ reminder: Reminder) {
        reminders.removeAll { $0.id == reminder.id }
        saveReminders()
    }

    private func saveReminders() {
        if let data = try? JSONEncoder().encode(reminders) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func loadReminders() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([Reminder].self, from: data) else { return }
        reminders = saved
    }

    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = 0.48
        utterance.pitchMultiplier = 0.88
        synthesizer.speak(utterance)
    }

    func toggleListening() {
        if isListening { stopListening(); return }
        requestPermissions()
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            response = "Speech recognition is currently unavailable."
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: .duckOthers)
            try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
            recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
            guard let recognitionRequest else { return }
            recognitionRequest.shouldReportPartialResults = true
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                recognitionRequest.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            isListening = true
            status = "LISTENING"
            response = "Listening. Speak a command."
            recognitionTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.command = result.bestTranscription.formattedString
                        if result.isFinal {
                            let finalText = self.command
                            self.stopListening()
                            self.command = finalText
                            self.submit()
                        }
                    }
                    if error != nil { self.stopListening() }
                }
            }
        } catch {
            response = "Could not start the microphone. Check app permissions."
            stopListening()
        }
    }

    func stopListening() {
        if audioEngine.isRunning { audioEngine.stop(); audioEngine.inputNode.removeTap(onBus: 0) }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        isListening = false
        status = "STANDBY"
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    private func open(_ url: String) {
        guard let url = URL(string: url) else { return }
        UIApplication.shared.open(url)
    }
}

struct ContentView: View {
    @StateObject private var vm = JarvisViewModel()
    @FocusState private var commandFocused: Bool

    var body: some View {
        ZStack {
            Color(red: 0.015, green: 0.035, blue: 0.075).ignoresSafeArea()
            GeometryReader { geo in
                Circle()
                    .stroke(Color.cyan.opacity(0.08), lineWidth: 1)
                    .frame(width: geo.size.width * 1.15)
                    .position(x: geo.size.width / 2, y: 90)
                Circle()
                    .stroke(Color.cyan.opacity(0.06), lineWidth: 1)
                    .frame(width: geo.size.width * 0.82)
                    .position(x: geo.size.width / 2, y: 90)
            }.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    header
                    reactor
                    responsePanel
                    commandPanel
                    quickActions
                    remindersPanel
                    historyPanel
                    Text("J.A.R.V.I.S. • PERSONAL ASSISTANT INTERFACE")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(.cyan.opacity(0.4))
                        .padding(.top, 8)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 36)
            }
        }
        .tint(.cyan)
        .onAppear { vm.requestPermissions() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("STARK INDUSTRIES")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(3).foregroundStyle(.cyan)
                Text("J.A.R.V.I.S.")
                    .font(.system(size: 30, weight: .light, design: .rounded))
                    .tracking(5).foregroundStyle(.white)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Circle().fill(vm.isListening ? .green : .cyan).frame(width: 7, height: 7)
                Text(vm.status)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.5).foregroundStyle(.cyan)
            }
        }
    }

    private var reactor: some View {
        ZStack {
            ForEach(0..<4) { i in
                Circle()
                    .stroke(Color.cyan.opacity(i == 0 ? 0.8 : 0.22), lineWidth: i == 0 ? 1.5 : 1)
                    .frame(width: CGFloat(142 + i * 25), height: CGFloat(142 + i * 25))
            }
            Circle().fill(RadialGradient(colors: [.cyan.opacity(0.3), .blue.opacity(0.08), .clear], center: .center, startRadius: 4, endRadius: 80))
                .frame(width: 160, height: 160)
            Image(systemName: "sparkle")
                .font(.system(size: 52, weight: .ultraLight))
                .foregroundStyle(.cyan)
                .shadow(color: .cyan, radius: 18)
            VStack {
                Spacer()
                Text("CORE ONLINE")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(2).foregroundStyle(.cyan.opacity(0.85))
                    .offset(y: 72)
            }.frame(height: 150)
        }
        .frame(height: 190)
        .padding(.vertical, 4)
    }

    private var responsePanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("ASSISTANT OUTPUT", icon: "waveform")
            Text(vm.response)
                .font(.system(size: 15, weight: .regular, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.cyan.opacity(0.07))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.cyan.opacity(0.28), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var commandPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                TextField("Give J.A.R.V.I.S. a command...", text: $vm.command, axis: .vertical)
                    .font(.system(size: 14))
                    .focused($commandFocused)
                    .submitLabel(.send)
                    .onSubmit { vm.submit(); commandFocused = false }
                    .lineLimit(1...3)
                Button { vm.submit(); commandFocused = false } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 27))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.white.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.cyan.opacity(0.3), lineWidth: 1))
            HStack {
                Button { vm.toggleListening() } label: {
                    Label(vm.isListening ? "STOP LISTENING" : "VOICE COMMAND", systemImage: vm.isListening ? "stop.circle" : "mic.fill")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(1)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(vm.isListening ? Color.red.opacity(0.18) : Color.cyan.opacity(0.15))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(vm.isListening ? Color.red.opacity(0.5) : Color.cyan.opacity(0.45), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Button { vm.speak(vm.response) } label: {
                    Image(systemName: "speaker.wave.2.fill")
                        .frame(width: 48, height: 42)
                        .background(Color.cyan.opacity(0.1))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.3), lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("QUICK COMMANDS", icon: "command")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                quickButton("System status", icon: "cpu", command: "System status")
                quickButton("Current time", icon: "clock", command: "What time is it?")
                quickButton("Today's date", icon: "calendar", command: "What is today's date?")
                quickButton("My reminders", icon: "bell", command: "Show reminders")
            }
        }
    }

    private var remindersPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("REMINDER LOG", icon: "bell.badge")
            if vm.reminders.isEmpty {
                Text("No reminders stored.")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.vertical, 8)
            } else {
                ForEach(vm.reminders) { item in
                    HStack {
                        Image(systemName: "circle.inset.filled").font(.system(size: 8)).foregroundStyle(.cyan)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.system(size: 13)).foregroundStyle(.white)
                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.cyan.opacity(0.6))
                        }
                        Spacer()
                        Button { vm.deleteReminder(item) } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                        }
                    }.padding(11).background(Color.white.opacity(0.04)).clipShape(RoundedRectangle(cornerRadius: 9))
                }
            }
        }
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("ACTIVITY", icon: "list.bullet.rectangle")
            ForEach(Array(vm.history.prefix(5).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.cyan.opacity(0.65))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.2))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.cyan.opacity(0.16), lineWidth: 1))
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(1.6).foregroundStyle(.cyan)
    }

    private func quickButton(_ title: String, icon: String, command: String) -> some View {
        Button { vm.process(command) } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.cyan.opacity(0.07))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.22), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }
}
