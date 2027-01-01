import EraCore
import Foundation
import Testing
@testable import EraVoice

/// The words are in the file name.
private struct Typed: Transcriber {
    func transcribe(wav: URL, terms: [String]) async throws -> Heard { .text(wav.lastPathComponent) }
}

/// Answers when it is told to, and knows what it was asked to forget.
private actor SlowInterpreter: Interpreter {
    private(set) var asked: [String] = []
    private(set) var forgotten = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var isOpen: Bool
    let answer: Interpretation
    init(_ answer: Interpretation, isOpen: Bool = true) { self.answer = answer; self.isOpen = isOpen }
    func warmUp() {}
    func interpret(_ turn: InterpreterTurn) async throws -> Interpretation { try await interpret(turn) { _ in } }
    func interpret(_ turn: InterpreterTurn, early: @escaping @Sendable (Interpretation) -> Void) async throws -> Interpretation {
        asked.append(turn.userSaid)
        early(answer)
        if !isOpen { await withCheckedContinuation { gate = $0 } }
        return answer
    }
    func forget(_ turn: UUID) async { forgotten += 1; open() }
    func open() { isOpen = true; gate?.resume(); gate = nil }
    func close() {}
}

private final class Notes: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var value: [String] { lock.withLock { all } }
    func add(_ s: String) { lock.withLock { all.append(s) } }
    var early: Early { Early(heard: { self.add($0.map { $0 ? "complete" : "open" } ?? "unknown") }, reply: { self.add($0) }) }
}

@Suite struct GuessTests {
    private let logo = request(.call, risk: .low, prompt: "Yeni logoyu beğendin mi?")
    private func wav(_ words: String) -> URL { URL(fileURLWithPath: "/nowhere/" + words) }

    @Test func aGuessIsTheAnswerWhenNothingFollows() async {
        let i = SlowInterpreter(Interpretation(.approve)), c = RequestConversation(request: logo, transcriber: Typed(), interpreter: i), notes = Notes()
        _ = await c.open()
        await c.guess(wav: wav("Evet."), over: nil, early: notes.early)
        let step = await c.hearGuessed()
        #expect(step?.commit?.verdict == .allow && step?.heard == "Evet.")
        #expect(notes.value == ["complete", step?.text])
        #expect(await i.asked.isEmpty)
        // It is over, exactly as after `hear`.
        #expect(await c.hear(wav: wav("Evet.")).commit == nil)
        #expect(await c.hearGuessed() == nil)
    }

    /// "Evet" ... "ama önce rengi değiştir": the yes must be gone completely.
    @Test func aDroppedGuessLeavesNothing() async {
        let i = SlowInterpreter(Interpretation(.instruct, instruction: "Önce rengi değiştir.")), c = RequestConversation(request: logo, transcriber: Typed(), interpreter: i)
        _ = await c.open()
        await c.guess(wav: wav("Evet."), over: nil, early: Early())
        await c.dropGuess()
        #expect(await c.hearGuessed() == nil)
        #expect(await i.forgotten == 0)
        let step = await c.hear(wav: wav("Evet ama önce rengi değiştir."))
        #expect(step.commit?.verdict == .instruct && step.commit?.text?.contains("Önce rengi değiştir.") == true)
        #expect(await i.asked == ["Evet ama önce rengi değiştir."])
    }

    @Test func theModelForgetsWhatItWasAskedTooEarly() async throws {
        let i = SlowInterpreter(Interpretation(.tell, reply: "Güzel."), isOpen: false), c = RequestConversation(request: logo, transcriber: Typed(), interpreter: i)
        _ = await c.open()
        await c.guess(wav: wav("Bence renkleri biraz"), over: nil, early: Early())
        while await i.asked.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        // Hearing the whole recording drops the guess by itself.
        _ = await c.hear(wav: wav("Bence renkleri biraz soluk ama güzel."))
        #expect(await i.forgotten == 1)
        #expect(await i.asked == ["Bence renkleri biraz", "Bence renkleri biraz soluk ama güzel."])
    }

    /// The sound of the reply is made while the model still writes the instruction, but not for something that is read back first.
    @Test func theReplyIsKnownEarly() async throws {
        let i = SlowInterpreter(Interpretation(.tell, reply: "Sevindim."), isOpen: false), notes = Notes()
        let c = RequestConversation(request: logo, transcriber: Typed(), interpreter: i)
        _ = await c.open()
        await c.guess(wav: wav("Renkler bence çok canlı olmuş."), over: nil, early: notes.early)
        for _ in 0..<500 where notes.value.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(notes.value.count == 3 && notes.value[1].hasPrefix("Sevindim."), "\(notes.value)")
        await i.open()
        let step = await c.hearGuessed()
        #expect(step?.text == notes.value[1])
        // As soon as the reply is known the phone need not wait for the rest either.
        #expect(notes.value[0] == "open" && notes.value[2] == "complete")
    }

    @Test func halfASentenceStaysOpen() async {
        let c = RequestConversation(request: logo, transcriber: Typed(), interpreter: SlowInterpreter(Interpretation(.unclear))), notes = Notes()
        _ = await c.open()
        await c.guess(wav: wav("Renkleri güzel ama"), over: nil, early: notes.early)
        _ = await c.hearGuessed()
        #expect(notes.value.contains("open") && !notes.value.contains("complete"))
    }

    /// The phone heard itself. The held text should go on at once, not after the patience for a thought.
    @Test func whatWasNoAnswerIsOverAtOnce() async {
        let c = RequestConversation(request: logo, transcriber: Typed(), interpreter: SlowInterpreter(Interpretation(.unclear))), notes = Notes()
        _ = await c.open()
        await c.guess(wav: wav("Yeni logoyu"), over: "Merhaba. Yeni logoyu beğendin mi?", early: notes.early)
        #expect(await c.hearGuessed()?.resumes == true && notes.value == ["complete"])
    }

    /// "Evet" ... "ama önce yedek al": what cannot be undone leaves a little more time than everything else.
    @Test func aYesThatCannotBeTakenBackIsNotRushed() async throws {
        func after(_ words: String, _ risk: Risk) async throws -> (Duration, [String]) {
            let c = RequestConversation(request: request(.call, risk: risk, prompt: "Eski tabloyu sileyim mi?"), transcriber: Typed(), interpreter: SlowInterpreter(Interpretation(.unclear))), notes = Notes()
            _ = await c.open()
            let from = ContinuousClock.now
            await c.guess(wav: wav(words), over: nil, early: notes.early)
            while !notes.value.contains("complete"), ContinuousClock.now - from < .seconds(5) { try await Task.sleep(for: .milliseconds(5)) }
            return (ContinuousClock.now - from, notes.value)
        }
        let yes = try await after("Evet.", .high), no = try await after("Hayır.", .high)
        #expect(yes.0 > .milliseconds(340) && !yes.1.contains("open"), "\(yes)")
        #expect(no.0 < .milliseconds(300), "\(no)")
    }

    @Test func whatTheAgentDoesNowIsToldWithoutAPicture() {
        var t = InterpreterTurn(question: "", options: [], allowsMultiple: false, readBack: nil, review: [], lastSpoken: "", userSaid: "Ne yapıyorsun?")
        #expect(!ClaudeInterpreter.message(t).contains("agent_now"))
        t.live = LiveView(name: nil, isShown: false)
        t.live.doing = "the agent works; right now: Testler çalışıyor."
        #expect(ClaudeInterpreter.message(t).contains("\"agent_now\":\"the agent works") && ClaudeInterpreter.message(t).contains("Never say that something is finished"))
    }

    @Test func nothingIsWrittenTwice() {
        var t = InterpreterTurn(question: "Yeni logoyu beğendin mi?", options: [], allowsMultiple: false, readBack: nil, review: [], lastSpoken: "", userSaid: "Yazıyı büyüt.")
        #expect(ClaudeInterpreter.message(t).contains("word for word") && ClaudeInterpreter.message(t).contains("without thinking") && !ClaudeInterpreter.message(t).contains("said_before"))
        t.saidBefore = ["Rengi mavi yap."]
        #expect(ClaudeInterpreter.message(t).contains("noted already"))
        // What is read back is corrected as a whole.
        t.readBack = "Şunu iletiyorum: Eski formu sil."
        #expect(ClaudeInterpreter.message(t).hasPrefix("UTTERANCE"))
    }

    @Test func likelyRepliesChangeNothing() async {
        let form = request(.call, prompt: "Formu Ahmet Bey'e göndereyim mi?"), c = RequestConversation(request: form, transcriber: Typed(), interpreter: SlowInterpreter(Interpretation(.unclear)))
        _ = await c.open()
        let replies = await c.likelyReplies()
        #expect(replies.first == "Tamam, onayını aldım." && replies.count == 2)
        let step = await c.hear(wav: wav("Evet."))
        #expect(step.commit?.verdict == .allow && step.text == replies[0])
    }
}

@Suite struct CompletenessTests {
    @Test(arguments: ["Evet.", "Hayır.", "Tamam.", "Onaylıyorum.", "Olur, devam et.", "Formu gönderme, telefon numarası yanlış.", "Butonu büyüt.", "Kaç test kaldı?", "Bir sorun yok.", "Sonra bakarız.",
                      "Şu an müsait değilim.", "Çok beğendim.", "Son commit'i geri al ama dosyaları silme.", "Testleri çalıştırmanı istiyorum.", "Bunu yapabilir misin?", "Rengi mavi olsun."])
    func finished(_ text: String) { #expect(Completeness.of(text) == true, "\(text)") }

    /// Whisper puts a full stop behind nearly everything.
    @Test(arguments: ["Tamam ama.", "Önce testleri çalıştır ve", "Şey.", "Bir de", "Çünkü", "Rengi mavi yap, bir de.", "Logoyu", "Yeni sürümü staging'e.", "Test bitince.", "Dosyaları silip", "Sayfayı açarken.",
                      "Hani o geçen seferki...", "Deploy etmeden önce", "Butonu büyüt,", "Ana sayfadaki"])
    func open(_ text: String) { #expect(Completeness.of(text) == false, "\(text)") }

    @Test func nobodyKnows() {
        #expect(Completeness.of("") == nil)
        #expect(Completeness.of("Ana sayfa.") == nil)
        let colours = [Choice(id: "1", label: "Kırmızı"), Choice(id: "2", label: "Mavi")]
        #expect(Completeness.of("Kırmızı.", choices: colours) == true)
        // "Bir dakika", "ilk olarak" ... or the first option.
        for w in ["Bir.", "İlk"] { #expect(Completeness.of(w, choices: colours) == false) }
        for w in ["Birinci.", "İkinci olsun.", "Bir numara."] { #expect(Completeness.of(w, choices: colours) == true, "\(w)") }
        #expect(Completeness.of("Su.", choices: [Choice(id: "1", label: "Su"), Choice(id: "2", label: "Çay")]) == true)
    }
}

/// `claude` and `whisper-server` replaced by small scripts.
@Suite struct WarmProgramTests {
    private func script(_ body: String, _ name: String = "claude") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("era-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    private func turn(_ words: String) -> InterpreterTurn {
        InterpreterTurn(question: "q", options: [], allowsMultiple: false, readBack: nil, review: [], lastSpoken: "q", userSaid: words)
    }

    /// Streams like Claude Code. "yavaş" is answered only by an interrupt; what it was sent goes to a file.
    private let claude = #"""
    #!/usr/bin/perl
    use JSON::PP; $| = 1; my $slow = 0;
    open(my $log, ">", "$0.log"); $log->autoflush(1);
    sub out { print encode_json($_[0]), "\n" }
    sub piece { out({type=>"stream_event", event=>{type=>"content_block_delta", delta=>{type=>"text_delta", text=>$_[0]}}}) }
    while (<STDIN>) {
      my $m = decode_json($_);
      if ($m->{type} eq "control_request") { print $log "interrupt\n"; if ($slow) { $slow = 0; out({type=>"result", is_error=>JSON::PP::true, result=>""}) } next }
      my $t = $m->{message}{content}; print $log ($t =~ /forget the last/ ? "note " : ""), ($t =~ /slow words/ ? "slow" : "quick"), "\n";
      out({type=>"stream_event", event=>{type=>"message_start"}});
      if ($t =~ /slow words/) { $slow = 1; piece('{"intent":"te'); next }
      piece('{"intent":"tell","rep'); piece('ly":"Sevindim."'); piece(',"done":true'); select(undef, undef, undef, 0.3); piece(',"instruction":"x"}');
      select(undef, undef, undef, 0.5); out({type=>"result", is_error=>JSON::PP::false, result=>'{"intent":"tell","reply":"Sevindim.","done":true,"instruction":"x"}'});
    }
    """#

    @Test func theAnswerIsReadWhileItIsWritten() async throws {
        let url = try script(claude), notes = Notes()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let i = ClaudeInterpreter(claudePath: url.path, model: "x", request: request(.call), history: [], timeout: 5)
        let all = try await i.interpret(turn("quick")) { notes.add($0.reply ?? "") }
        #expect(all.reply == "Sevindim." && all.instruction == "x" && notes.value == ["Sevindim."])
        // The first turn has not been closed by the process yet; the second has to wait for that.
        #expect(try await i.interpret(turn("quick again")).reply == "Sevindim.")
        await i.close()
    }

    @Test func aTurnCanBeStoppedAndForgotten() async throws {
        let url = try script(claude)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let i = ClaudeInterpreter(claudePath: url.path, model: "x", request: request(.call), history: [], timeout: 5)
        let words = turn("slow words"), slow = Task { try await i.interpret(words) }
        let log = { (try? String(contentsOf: URL(fileURLWithPath: url.path + ".log"), encoding: .utf8)) ?? "" }
        for _ in 0..<500 where !log().contains("slow") { try await Task.sleep(for: .milliseconds(5)) }
        await i.forget(words.id)
        await #expect(throws: (any Error).self) { try await slow.value }
        #expect(try await i.interpret(turn("quick")).reply == "Sevindim.")
        #expect(log().hasPrefix("slow\ninterrupt\n") && log().contains("note quick"), "\(log())")
        // Dropped before it was sent: the model never sees it.
        let gone = Task { try? await Task.sleep(for: .milliseconds(20)); return try await i.interpret(turn("slow words")) }
        gone.cancel()
        await #expect(throws: (any Error).self) { try await gone.value }
        #expect(try await i.interpret(turn("quick")).reply == "Sevindim.")
        #expect(log().components(separatedBy: "slow").count == 2)
        await i.close()
    }

    /// Somebody who speaks into the greeting makes a pause while the process still gets ready.
    @Test func droppingWordsItNeverSawDoesNotStopTheWarmUp() async throws {
        let url = try script(#"""
        #!/usr/bin/perl
        use JSON::PP; $| = 1; my $n = 0;
        open(my $log, ">>", "$0.log"); $log->autoflush(1); print $log "start\n";
        while (<STDIN>) {
          my $m = decode_json($_);
          if ($m->{type} eq "control_request") { print $log "interrupt\n"; next }
          my $t = $m->{message}{content}; print $log ($t =~ /forget the last/ ? "note " : ""), ($t =~ /"user_said":"([^"]*)"/ ? $1 : "warm-up"), "\n";
          select(undef, undef, undef, 0.8) if !$n++;
          print encode_json({type=>"result", is_error=>JSON::PP::false, result=>'{"intent":"tell","reply":"Tamam.","done":true}'}), "\n";
        }
        """#)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let r = request(.call, risk: .low), c = RequestConversation(request: r, transcriber: Typed(), interpreter: ClaudeInterpreter(claudePath: url.path, model: "x", request: r, history: [], timeout: 5))
        _ = await c.open()
        try await Task.sleep(for: .milliseconds(200))
        await c.guess(wav: URL(fileURLWithPath: "/x/Ana"), over: nil, early: Early())
        try await Task.sleep(for: .milliseconds(100))
        await c.dropGuess()
        #expect(await c.hear(wav: URL(fileURLWithPath: "/x/quick")).problem == nil)
        await c.close()
        let log = try String(contentsOfFile: url.path + ".log", encoding: .utf8)
        #expect(log == "start\nwarm-up\nquick\n", "\(log)")
    }

    private let server = #"""
    #!/usr/bin/perl
    use IO::Socket::INET; my %a = @ARGV; my $port; for (0..$#ARGV) { $port = $ARGV[$_+1] if $ARGV[$_] eq "--port" }
    my $s = IO::Socket::INET->new(LocalAddr=>"127.0.0.1", LocalPort=>$port, Listen=>5, ReuseAddr=>1) or die;
    while (my $c = $s->accept) {
      my ($n, $first) = (0, scalar <$c>); while (<$c>) { $n = $1 if /^content-length: (\d+)/i; last if /^\r?\n$/ }
      my $b = ""; read($c, $b, $n) if $n; exit 1 if $b =~ /die now/;
      print $c "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nEvet.\n"; close $c;
    }
    """#

    @Test func theServerStaysWarmAndComesBack() async throws {
        let url = try script(server, "whisper-server"), folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("a.wav")
        try Wave.write([Int16](repeating: 0, count: 1600), to: wav)
        let s = WhisperServer()
        await #expect(throws: (any Error).self) { try await s.text(of: wav, prompt: "", timeout: 2) }
        await s.prepare(whisperPath: folder.appendingPathComponent("whisper-cli").path, modelPath: "/m")
        #expect(try await s.text(of: wav, prompt: "x", timeout: 5).contains("Evet."))
        let port = try #require(await s.port)
        await #expect(throws: (any Error).self) { try await s.text(of: wav, prompt: "die now", timeout: 5) }
        #expect(try await s.text(of: wav, prompt: "x", timeout: 5).contains("Evet."))
        #expect(await s.port != port)
        let pid = try #require(await s.processId)
        await s.stop()
        for _ in 0..<400 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(kill(pid, 0) != 0)
        #expect(await s.processId == nil)
    }

    /// With the memory full, loading takes long. Only the first one waits for it, and later it is used all the same.
    @Test func aLateServerHoldsUpNobodyTwice() async throws {
        let url = try script(server.replacingOccurrences(of: "my $s = ", with: "sleep 5; my $s = "), "whisper-server"), folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("a.wav")
        try Wave.write([Int16](repeating: 0, count: 1600), to: wav)
        let s = WhisperServer()
        await s.prepare(whisperPath: folder.appendingPathComponent("whisper-cli").path, modelPath: "/m")
        await #expect(throws: (any Error).self) { try await s.text(of: wav, prompt: "", timeout: 5) }
        let from = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await s.text(of: wav, prompt: "", timeout: 5) }
        #expect(ContinuousClock.now - from < .seconds(0.5))
        var text: String?
        for _ in 0..<100 where text == nil { try await Task.sleep(for: .milliseconds(100)); text = try? await s.text(of: wav, prompt: "", timeout: 5) }
        #expect(text?.contains("Evet.") == true)
        await s.stop()
    }

    @Test func itRestsByItself() async throws {
        let url = try script(server, "whisper-server"), folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let s = WhisperServer(restAfter: 0.3)
        await s.prepare(whisperPath: folder.appendingPathComponent("whisper-cli").path, modelPath: "/m")
        #expect(await s.processId != nil)
        for _ in 0..<400 { if await s.processId == nil { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await s.processId == nil)
    }
}
