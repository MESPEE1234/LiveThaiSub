import Foundation

struct Language: Identifiable, Hashable {
    let id: String            // translation code
    let name: String
    let visionCodes: [String]
    let speechLocale: String

    // เพิ่มภาษาใหม่ได้โดยเติมแถวในนี้
    static let sources: [Language] = [
        .init(id: "en", name: "อังกฤษ", visionCodes: ["en-US"], speechLocale: "en-US"),
        .init(id: "ja", name: "ญี่ปุ่น", visionCodes: ["ja-JP"], speechLocale: "ja-JP"),
        .init(id: "ko", name: "เกาหลี", visionCodes: ["ko-KR"], speechLocale: "ko-KR"),
        .init(id: "zh-Hans", name: "จีน", visionCodes: ["zh-Hans", "zh-Hant"], speechLocale: "zh-CN"),
        .init(id: "es", name: "สเปน", visionCodes: ["es-ES"], speechLocale: "es-ES"),
        .init(id: "fr", name: "ฝรั่งเศส", visionCodes: ["fr-FR"], speechLocale: "fr-FR"),
        .init(id: "de", name: "เยอรมัน", visionCodes: ["de-DE"], speechLocale: "de-DE"),
        .init(id: "it", name: "อิตาลี", visionCodes: ["it-IT"], speechLocale: "it-IT"),
        .init(id: "ru", name: "รัสเซีย", visionCodes: ["ru-RU"], speechLocale: "ru-RU"),
    ]
    static let targets: [Language] =
        [.init(id: "th", name: "ไทย", visionCodes: ["th-TH"], speechLocale: "th-TH")] + sources

    static func source(_ id: String) -> Language { sources.first { $0.id == id } ?? sources[0] }
    static func target(_ id: String) -> Language { targets.first { $0.id == id } ?? targets[0] }
}
