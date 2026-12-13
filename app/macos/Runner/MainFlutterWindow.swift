import AVFoundation
import Cocoa
import FlutterMacOS
import Speech

class MainFlutterWindow: NSWindow {
  private var speech: SpeechBridge?
  private var live: LiveBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    speech = SpeechBridge(messenger: flutterViewController.engine.binaryMessenger)
    live = LiveBridge(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

/// Voz do Multua na conversa de apresentação: fala com o sintetizador do macOS
/// (voz pt-BR, de preferência a Luciana melhorada) e ouve com o reconhecimento de
/// fala do próprio Mac, mandando o texto parcial enquanto a pessoa fala e gravando
/// o áudio num WAV para virar amostra de voz.
final class SpeechBridge: NSObject, FlutterStreamHandler, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
  private let methods: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var sink: FlutterEventSink?

  private let synth = AVSpeechSynthesizer()
  private var speakDone: FlutterResult?
  private var player: AVAudioPlayer?
  private var playDone: FlutterResult?

  private let engine = AVAudioEngine()
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var file: AVAudioFile?
  private var fileURL: URL?
  private var lastText = ""

  init(messenger: FlutterBinaryMessenger) {
    methods = FlutterMethodChannel(name: "multua/speech", binaryMessenger: messenger)
    events = FlutterEventChannel(name: "multua/speech/events", binaryMessenger: messenger)
    super.init()
    synth.delegate = self
    events.setStreamHandler(self)
    methods.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  func onListen(withArguments _: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError? {
    sink = eventSink
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  private func send(_ e: [String: Any]) {
    DispatchQueue.main.async { self.sink?(e) }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "authorize":
      SFSpeechRecognizer.requestAuthorization { status in
        DispatchQueue.main.async { result(status == .authorized) }
      }
    case "speak":
      let args = call.arguments as? [String: Any] ?? [:]
      speak(args["text"] as? String ?? "", rate: args["rate"] as? Double, result: result)
    case "play":
      let args = call.arguments as? [String: Any] ?? [:]
      play(args["path"] as? String ?? "", result: result)
    case "stopSpeaking":
      synth.stopSpeaking(at: .immediate)
      if let p = player, p.isPlaying {
        p.stop()
        playDone?(false)
        playDone = nil
      }
      result(nil)
    case "listen":
      do {
        try listen()
        result(nil)
      } catch {
        result(FlutterError(code: "listen", message: error.localizedDescription, details: nil))
      }
    case "stopListening":
      result(stopListening())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // Fala ---------------------------------------------------------------------

  private func voice() -> AVSpeechSynthesisVoice? {
    let pt = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "pt-BR" }
    return pt.first { $0.name.contains("Luciana") && $0.quality != .default }
      ?? pt.first { $0.quality.rawValue == 3 } // .premium (3) só existe como símbolo a partir do macOS 13
      ?? pt.first { $0.quality == .enhanced }
      ?? pt.first { $0.name.contains("Luciana") }
      ?? AVSpeechSynthesisVoice(language: "pt-BR")
  }

  private func speak(_ text: String, rate: Double?, result: @escaping FlutterResult) {
    speakDone?(false)
    speakDone = result
    let u = AVSpeechUtterance(string: text)
    u.voice = voice()
    u.rate = Float(rate ?? Double(AVSpeechUtteranceDefaultSpeechRate))
    synth.speak(u)
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) {
    speakDone?(true)
    speakDone = nil
  }

  func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) {
    speakDone?(false)
    speakDone = nil
  }

  /// Toca um WAV (a voz neural vinda da API) e só responde quando termina.
  private func play(_ path: String, result: @escaping FlutterResult) {
    playDone?(false)
    playDone = nil
    do {
      let p = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
      p.delegate = self
      player = p
      playDone = result
      if !p.play() {
        playDone = nil
        result(false)
      }
    } catch {
      result(FlutterError(code: "play", message: error.localizedDescription, details: nil))
    }
  }

  func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully ok: Bool) {
    playDone?(ok)
    playDone = nil
  }

  // Escuta -------------------------------------------------------------------

  private func listen() throws {
    _ = stopListening()
    guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "pt-BR")), rec.isAvailable else {
      throw NSError(domain: "multua", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "o reconhecimento de fala em português não está disponível neste Mac",
      ])
    }
    recognizer = rec
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
    request = req
    lastText = ""

    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("multua-conversa-\(Int(Date().timeIntervalSince1970 * 1000)).wav")
    fileURL = url
    file = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: format.sampleRate,
        AVNumberOfChannelsKey: format.channelCount,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
      ],
      commonFormat: format.commonFormat,
      interleaved: format.isInterleaved
    )

    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      guard let self else { return }
      self.request?.append(buffer)
      try? self.file?.write(from: buffer)
      if let ch = buffer.floatChannelData?[0] {
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let rms = sqrt(sum / Float(max(n, 1)))
        let db = 20 * log10(max(rms, 0.000_01))
        self.send(["type": "level", "value": Double(min(max((db + 50) / 50, 0), 1))])
      }
    }
    engine.prepare()
    try engine.start()

    task = rec.recognitionTask(with: req) { [weak self] res, err in
      guard let self else { return }
      if let res {
        self.lastText = res.bestTranscription.formattedString
        self.send(["type": res.isFinal ? "final" : "partial", "text": self.lastText])
      }
      if let err, self.lastText.isEmpty {
        self.send(["type": "error", "message": err.localizedDescription])
      }
    }
  }

  /// Para de ouvir e devolve o texto reconhecido e o caminho do WAV gravado.
  private func stopListening() -> [String: Any]? {
    guard request != nil || engine.isRunning else { return nil }
    engine.inputNode.removeTap(onBus: 0)
    if engine.isRunning { engine.stop() }
    request?.endAudio()
    task?.finish()
    request = nil
    task = nil
    file = nil  // fecha o arquivo
    let out: [String: Any] = ["text": lastText, "path": fileURL?.path ?? ""]
    fileURL = nil
    return out
  }
}

/// Conversa ao vivo com o clone: microfone sempre aberto (com cancelamento de eco,
/// para o clone não ouvir a própria voz) e a fala tocada pelo mesmo motor de áudio.
/// O reconhecimento roda no Mac e recomeça a cada vez que a pessoa termina de falar.
final class LiveBridge: NSObject, FlutterStreamHandler {
  private let methods: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var sink: FlutterEventSink?

  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let playFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
  private var attached = false
  private var running = false
  private var echoCancel = false
  /// O que a pessoa fala em cada turno vai para um WAV (só o microfone dela, com o
  /// eco do clone já tirado), que vira amostra de voz para o treino.
  private var monoFormat: AVAudioFormat?
  private var turnFile: AVAudioFile?
  private var turnURL: URL?

  private let lock = NSLock()
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var text = ""
  private var turn = 0

  private var waiting: [Int: FlutterResult] = [:]
  private var nextPlay = 0

  init(messenger: FlutterBinaryMessenger) {
    methods = FlutterMethodChannel(name: "multua/live", binaryMessenger: messenger)
    events = FlutterEventChannel(name: "multua/live/events", binaryMessenger: messenger)
    super.init()
    events.setStreamHandler(self)
    methods.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  func onListen(withArguments _: Any?, eventSink: @escaping FlutterEventSink) -> FlutterError? {
    sink = eventSink
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  private func send(_ e: [String: Any]) {
    DispatchQueue.main.async { self.sink?(e) }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "start":
      do {
        result(try start())
      } catch {
        result(FlutterError(code: "live", message: error.localizedDescription, details: nil))
      }
    case "next":
      result(newTurn())
    case "play":
      play(args["path"] as? String ?? "", result: result)
    case "playPcm":
      let data = (args["data"] as? FlutterStandardTypedData)?.data ?? Data()
      playPcm(data, rate: (args["rate"] as? NSNumber)?.doubleValue ?? 24000, result: result)
    case "stopPlaying":
      stopPlaying()
      result(nil)
    case "stop":
      stop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Liga o microfone. Devolve true se o cancelamento de eco ficou ligado.
  private func start() throws -> Bool {
    if running { return echoCancel }
    guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "pt-BR")), rec.isAvailable else {
      throw NSError(domain: "multua", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "o reconhecimento de fala em português não está disponível neste Mac",
      ])
    }
    recognizer = rec
    // Cancelamento de eco: o que sai pelo alto-falante (a voz do clone) é tirado
    // do microfone, e a pessoa pode interromper falando por cima. Em alguns
    // aparelhos (fone Bluetooth, entrada e saída com taxas diferentes) o macOS
    // recusa (erro -10875); aí liga sem ele.
    do {
      try startEngine(voiceProcessing: true)
      echoCancel = true
    } catch {
      resetEngine()
      try startEngine(voiceProcessing: false)
      echoCancel = false
    }
    running = true
    _ = newTurn()
    return echoCancel
  }

  private func startEngine(voiceProcessing: Bool) throws {
    let input = engine.inputNode
    if !attached {
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: playFormat)
      attached = true
    }
    // O cancelamento de eco só abre (sem o erro -10875) se for ligado depois que
    // a saída já está no grafo; ligado antes, o macOS recusa no MacBook Air.
    if input.isVoiceProcessingEnabled != voiceProcessing {
      try input.setVoiceProcessingEnabled(voiceProcessing)
    }
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw NSError(domain: "multua", code: 4, userInfo: [
        NSLocalizedDescriptionKey: "nenhum microfone disponível",
      ])
    }
    input.removeTap(onBus: 0)
    // Com o cancelamento de eco o microfone chega em 9 canais iguais, e o
    // reconhecimento de fala ignora buffer multicanal: manda só o canal 0, mono.
    let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)!
    monoFormat = mono
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      guard let self, let src = buffer.floatChannelData?[0],
            let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else { return }
      one.frameLength = buffer.frameLength
      one.floatChannelData![0].update(from: src, count: Int(buffer.frameLength))
      self.lock.lock()
      let req = self.request
      let file = self.turnFile
      self.lock.unlock()
      req?.append(one)
      try? file?.write(from: one)
      if let ch = one.floatChannelData?[0] {
        let n = Int(one.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        let rms = sqrt(sum / Float(max(n, 1)))
        let db = 20 * log10(max(rms, 0.000_01))
        self.send(["type": "level", "value": Double(min(max((db + 50) / 50, 0), 1))])
      }
    }
    engine.prepare()
    try engine.start()
    player.play()
  }

  private func resetEngine() {
    engine.inputNode.removeTap(onBus: 0)
    if engine.isRunning { engine.stop() }
    try? engine.inputNode.setVoiceProcessingEnabled(false)
    engine.reset()
  }

  /// Fecha o turno atual (devolve o que a pessoa disse) e já começa a ouvir o próximo.
  private func newTurn() -> [String: Any] {
    lock.lock()
    let said = text
    request?.endAudio()
    task?.cancel()
    text = ""
    turn += 1
    let current = turn
    // Fecha o WAV do turno; só fica com ele se a pessoa disse algo.
    var saved = ""
    if let url = turnURL {
      turnFile = nil
      if said.trimmingCharacters(in: .whitespaces).isEmpty {
        try? FileManager.default.removeItem(at: url)
      } else {
        saved = url.path
      }
    }
    turnURL = nil
    if running, let mono = monoFormat {
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("multua-ligacao-\(Int(Date().timeIntervalSince1970 * 1000)).wav")
      turnFile = try? AVAudioFile(
        forWriting: url,
        settings: [
          AVFormatIDKey: kAudioFormatLinearPCM,
          AVSampleRateKey: mono.sampleRate,
          AVNumberOfChannelsKey: 1,
          AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false,
        ],
        commonFormat: .pcmFormatFloat32,
        interleaved: false
      )
      turnURL = turnFile == nil ? nil : url
    }
    let out: [String: Any] = ["text": said, "path": saved]
    guard running, let rec = recognizer else {
      request = nil
      task = nil
      lock.unlock()
      return out
    }
    let req = SFSpeechAudioBufferRecognitionRequest()
    req.shouldReportPartialResults = true
    if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
    request = req
    lock.unlock()
    task = rec.recognitionTask(with: req) { [weak self] res, err in
      guard let self else { return }
      self.lock.lock()
      let stale = current != self.turn
      if !stale, let res { self.text = res.bestTranscription.formattedString }
      let t = self.text
      self.lock.unlock()
      if stale { return }
      if let res {
        self.send(["type": res.isFinal ? "final" : "partial", "text": t])
      }
      // O reconhecimento encerra sozinho depois de um tempo em silêncio: recomeça.
      if (err != nil || res?.isFinal == true) && t.isEmpty && self.running {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
          if current == self.turn { _ = self.newTurn() }
        }
      }
    }
    return out
  }

  private func play(_ path: String, result: @escaping FlutterResult) {
    guard running else {
      result(false)
      return
    }
    do {
      let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
      guard let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
        result(false)
        return
      }
      try file.read(into: src)
      schedule(try convert(src), result: result)
    } catch {
      result(FlutterError(code: "play", message: error.localizedDescription, details: nil))
    }
  }

  /// Um pedaço de PCM 16 bits mono, como chega da voz em streaming.
  private func playPcm(_ data: Data, rate: Double, result: @escaping FlutterResult) {
    let n = data.count / 2
    guard running, n > 0,
          let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
          let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)),
          let out = src.floatChannelData?[0]
    else {
      result(false)
      return
    }
    src.frameLength = AVAudioFrameCount(n)
    data.withUnsafeBytes { raw in
      for i in 0..<n {
        out[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
      }
    }
    do {
      schedule(try convert(src), result: result)
    } catch {
      result(FlutterError(code: "play", message: error.localizedDescription, details: nil))
    }
  }

  /// Põe o áudio na fila do player; responde quando ele acaba de tocar.
  private func schedule(_ buffer: AVAudioPCMBuffer, result: @escaping FlutterResult) {
    let id = nextPlay
    nextPlay += 1
    waiting[id] = result
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async {
        if let r = self?.waiting.removeValue(forKey: id) { r(true) }
      }
    }
    if !player.isPlaying { player.play() }
  }

  private func convert(_ src: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
    if src.format == playFormat { return src }
    guard let conv = AVAudioConverter(from: src.format, to: playFormat) else {
      throw NSError(domain: "multua", code: 2, userInfo: [NSLocalizedDescriptionKey: "formato de áudio não suportado"])
    }
    let ratio = playFormat.sampleRate / src.format.sampleRate
    let cap = AVAudioFrameCount(Double(src.frameLength) * ratio) + 1024
    guard let out = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: cap) else {
      throw NSError(domain: "multua", code: 3, userInfo: [NSLocalizedDescriptionKey: "sem memória para o áudio"])
    }
    var given = false
    var err: NSError?
    conv.convert(to: out, error: &err) { _, status in
      if given {
        status.pointee = .endOfStream
        return nil
      }
      given = true
      status.pointee = .haveData
      return src
    }
    if let err { throw err }
    return out
  }

  /// Para a fala na hora (a pessoa interrompeu). Quem esperava recebe false.
  private func stopPlaying() {
    let pending = waiting
    waiting.removeAll()
    player.stop()
    if running { player.play() }
    for (_, r) in pending { r(false) }
  }

  private func stop() {
    stopPlaying()
    running = false
    engine.inputNode.removeTap(onBus: 0)
    if engine.isRunning { engine.stop() }
    lock.lock()
    request?.endAudio()
    task?.cancel()
    request = nil
    task = nil
    text = ""
    turn += 1
    turnFile = nil
    if let url = turnURL { try? FileManager.default.removeItem(at: url) }
    turnURL = nil
    lock.unlock()
    try? engine.inputNode.setVoiceProcessingEnabled(false)
  }
}
