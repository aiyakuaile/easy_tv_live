import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, AVSpeechSynthesizerDelegate {
  // AI 播报 TTS：系统 AVSpeechSynthesizer，speak 的 result 在播完/被停时回。
  private let synthesizer = AVSpeechSynthesizer()
  private var ttsPending: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    synthesizer.delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "EasyTvTts") {
      let channel = FlutterMethodChannel(name: "easy_tv_live/tts", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self else { result(nil); return }
        switch call.method {
        case "speak":
          let args = call.arguments as? [String: Any]
          self.speakTts(text: args?["text"] as? String ?? "", lang: args?["lang"] as? String ?? "zh-CN", voiceId: args?["voice"] as? String ?? "", result: result)
        case "voices":
          result(AVSpeechSynthesisVoice.speechVoices().map {
            ["id": $0.identifier, "name": $0.name, "locale": $0.language]
          })
        case "stop":
          self.synthesizer.stopSpeaking(at: .immediate)
          self.finishTts()
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  private func finishTts() {
    let pending = ttsPending
    ttsPending = nil
    pending?(true)
  }

  private func speakTts(text: String, lang: String, voiceId: String, result: @escaping FlutterResult) {
    if text.isEmpty { result(true); return }
    synthesizer.stopSpeaking(at: .immediate)
    finishTts()
    ttsPending = result
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = voiceId.isEmpty ? AVSpeechSynthesisVoice(language: lang) : (AVSpeechSynthesisVoice(identifier: voiceId) ?? AVSpeechSynthesisVoice(language: lang))
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
    utterance.pitchMultiplier = 1.05
    synthesizer.speak(utterance)
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    finishTts()
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    finishTts()
  }
}
