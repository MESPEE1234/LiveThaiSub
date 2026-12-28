import Foundation
import Translation

enum Engine: String, CaseIterable { case apple, google }

/// Translates only the newest text: when lines come faster than translations, old ones are skipped.
@MainActor
final class Translator: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?
    @Published private(set) var status = "กำลังตรวจ…"
    @Published private(set) var ready = false

    var onResult: (@MainActor (_ original: String, _ translated: String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var source = "en"
    private(set) var target = "th"
    var engine = Engine.apple
    var googleKey = ""

    private var viewSession: TranslationSession?
    private var directSession: TranslationSession?
    private var pending: String?
    private var working = false
    private var epoch = 0
    private var cache: [String: String] = [:]

    func setLanguages(source: String, target: String) {
        self.source = source
        self.target = target
        epoch += 1
        pending = nil
        cache = [:]
        viewSession = nil
        directSession = nil
        configuration = nil
        Task { await refresh() }
    }

    func refresh() async {
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        let current = epoch
        let availability = await LanguageAvailability().status(from: from, to: to)
        guard current == epoch else { return }
        switch availability {
        case .installed:
            ready = true
            status = "ภาษาพร้อมแล้ว"
            if configuration == nil { configuration = .init(source: from, target: to) }
        case .supported:
            ready = false
            status = "ต้องโหลดภาษาก่อน (ครั้งเดียว)"
        case .unsupported:
            ready = false
            status = "Apple ยังไม่รองรับคู่ภาษานี้"
        @unknown default:
            ready = false
            status = "ไม่ทราบสถานะภาษา"
        }
    }

    func download() {
        if configuration == nil {
            configuration = .init(source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
        } else {
            configuration?.invalidate()
        }
    }

    /// Called from `.translationTask`. The session lives only as long as this call.
    func hold(_ session: TranslationSession) async {
        do { try await session.prepareTranslation() } catch {
            if !Task.isCancelled { onError?("โหลดภาษา: \(error.localizedDescription)") }
        }
        await refresh()
        guard !Task.isCancelled else { return }
        viewSession = session
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        if viewSession === session { viewSession = nil }
    }

    func translate(_ text: String) {
        pending = text
        guard !working else { return }
        working = true
        Task {
            while let next = pending {
                pending = nil
                let current = epoch
                do {
                    let translated = try await perform(next)
                    if current == epoch { onResult?(next, translated) }
                } catch {
                    if current == epoch { onError?("แปล: \(error.localizedDescription)") }
                }
            }
            working = false
        }
    }

    func cancelPending() { pending = nil }

    private func perform(_ text: String) async throws -> String {
        if let hit = cache[text] { return hit }
        let result = engine == .google ? try await google(text) : try await apple(text)
        if cache.count > 500 { cache = [:] }
        cache[text] = result
        return result
    }

    private func apple(_ text: String) async throws -> String {
        // iOS 26 can translate without a visible view, which suits running behind another app.
        if #available(iOS 26.0, *) {
            let session = directSession ?? TranslationSession(
                installedSource: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
            directSession = session
            do {
                let response: TranslationSession.Response = try await session.translate(text)
                return response.targetText
            } catch {
                directSession = nil
                guard viewSession != nil else { throw error }
            }
        }
        guard let session = viewSession else { throw Failure("ยังไม่ได้โหลดภาษา") }
        let response: TranslationSession.Response = try await session.translate(text)
        return response.targetText
    }

    private func google(_ text: String) async throws -> String {
        guard !googleKey.isEmpty else { throw Failure("ยังไม่ได้ใส่ Google API key") }
        var request = URLRequest(url: URL(string: "https://translation.googleapis.com/language/translate/v2")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(googleKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.httpBody = try JSONEncoder().encode([
            "q": text, "source": source == "zh-Hans" ? "zh-CN" : source,
            "target": target == "zh-Hans" ? "zh-CN" : target, "format": "text",
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("Google ตอบกลับ \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        struct Reply: Decodable {
            struct Body: Decodable { struct Item: Decodable { let translatedText: String }; let translations: [Item] }
            let data: Body
        }
        guard let first = try JSONDecoder().decode(Reply.self, from: data).data.translations.first else {
            throw Failure("Google ไม่ส่งคำแปลกลับมา")
        }
        return first.translatedText
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
