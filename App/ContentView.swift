import SwiftUI
import Translation

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            settings
            // Kept in the same view tree so the translation session stays alive behind it.
            if model.browsing { BrowserScreen(browser: model.browser) }
        }
        .translationTask(model.translator.configuration) { session in
            await model.translator.hold(session)
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                modeSection
                browserSection
                startSection
                languageSection
                if model.mode == .subtitles { areaSection }
                engineSection
                troubleSection
            }
            .navigationTitle("ซับไทยสด")
        }
    }

    private var browserSection: some View {
        Section {
            Button { model.openBrowser() } label: { Label("เปิดเบราว์เซอร์แปลซับ", systemImage: "safari") }
        } header: {
            Text("ดูคลิปจากเว็บ")
        } footer: {
            Text("แถบคำแปลลากไปวางตรงไหนก็ได้และไม่มีกล่องดำ")
        }
    }

    private var modeSection: some View {
        Section {
            Picker("โหมด", selection: $model.mode) {
                Label("แปลตามซับ", systemImage: "captions.bubble").tag(CaptureMode.subtitles)
                Label("แปลตามเสียง", systemImage: "waveform").tag(CaptureMode.audio)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("โหมด")
        } footer: {
            Text(model.mode == .subtitles
                 ? "อ่านซับที่ฝังอยู่ในภาพแล้วแปลให้เอง ใช้ได้แม้ปิดเสียง"
                 : "ฟังเสียงพูดในคลิปแล้วแปลให้เอง ใช้กับคลิปที่ไม่มีซับ")
        }
    }

    private var startSection: some View {
        Section {
            FloatingPreview(window: model.window)
                .aspectRatio(model.window.canvas.width / model.window.canvas.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))

            Button {
                model.window.isOpen ? model.window.close() : model.window.open()
            } label: {
                Label(model.window.isOpen ? "ปิดหน้าต่างลอย" : "1. เปิดหน้าต่างลอย", systemImage: "pip.enter")
            }

            Label(model.capturing ? "หยุดแชร์หน้าจอ" : "2. เริ่มแชร์หน้าจอ",
                  systemImage: model.capturing ? "stop.circle.fill" : "record.circle")
                .foregroundStyle(model.capturing ? Color.red : Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay { BroadcastButton() }
        } header: {
            Text("ดูคลิปในแอปอื่น (หน้าต่างลอย)")
        } footer: {
            Text("กดข้อ 1 และ 2 แล้วสลับไปเปิดคลิปได้เลย ลากหน้าต่างลอยไปไว้ตรงที่ไม่บังซับ แอปไม่บันทึกภาพหรือเสียงไว้ ภาพอ่านในเครื่อง ส่วนเสียงบางภาษาอาจส่งไปถอดที่เซิร์ฟเวอร์ของ Apple")
        }
    }

    private var languageSection: some View {
        Section("ภาษา") {
            Picker("จาก", selection: $model.sourceID) {
                ForEach(Language.sources) { Text($0.name).tag($0.id) }
            }
            Picker("เป็น", selection: $model.targetID) {
                ForEach(Language.targets) { Text($0.name).tag($0.id) }
            }
            if model.engine == .apple {
                HStack {
                    Text(model.translator.status)
                        .foregroundStyle(model.translator.ready ? Color.green : Color.orange)
                    Spacer()
                    if !model.translator.ready {
                        Button("โหลดภาษา") { model.translator.download() }
                    }
                }
            }
        }
    }

    private var areaSection: some View {
        Section {
            Picker("ตำแหน่งซับ", selection: $model.area) {
                Text("ล่าง").tag(SubtitleArea.bottom)
                Text("บน").tag(SubtitleArea.top)
                Text("ทั้งจอ").tag(SubtitleArea.whole)
            }
            .pickerStyle(.segmented)
            if model.area != .whole {
                LabeledContent("อ่าน \(Int(model.bottomFraction * 100))% ของจอ") {
                    Slider(value: $model.bottomFraction, in: 0.2...0.9, step: 0.05)
                }
            }
        } header: {
            Text("ตำแหน่งซับในจอ")
        } footer: {
            Text(model.area == .whole
                 ? "ข้อความที่ค้างอยู่กับที่ เช่น เมนูหรือโลโก้ จะถูกข้ามหลังผ่านไปประมาณ 8 วินาที"
                 : "แอปหาเองว่าจอตั้งหรือนอนจากตัวหนังสือบนจอ ถ้าซับอยู่นอกช่วงที่อ่าน ให้เพิ่มเปอร์เซ็นต์หรือเลือกทั้งจอ")
        }
    }

    private var engineSection: some View {
        Section {
            LabeledContent("ขนาดตัวอักษร") {
                Slider(value: $model.fontSize, in: 40...96, step: 4)
            }
            Toggle("หน้าต่างลอยแบบแถบยาวเตี้ย", isOn: $model.longWindow)
            Picker("ข้อความชิด", selection: $model.textSide) {
                Text("ซ้าย").tag(TextSide.left)
                Text("กลาง").tag(TextSide.center)
                Text("ขวา").tag(TextSide.right)
            }
            Picker("ตัวแปล", selection: $model.engine) {
                Text("Apple (ฟรี ในเครื่อง)").tag(Engine.apple)
                Text("Google (ออนไลน์)").tag(Engine.google)
            }
            if model.engine == .google {
                SecureField("Google API key", text: $model.googleKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("การแสดงผลและตัวแปล")
        } footer: {
            if model.engine == .google { Text("ข้อความซับจะถูกส่งไปที่ Google เพื่อแปล ส่วนภาพและเสียงไม่ถูกส่ง") }
        }
    }

    private var troubleSection: some View {
        Section("ถ้าใช้ไม่ได้ ให้แคปส่วนนี้ส่งมา") {
            Text(model.report)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
            Button("คัดลอก") { UIPasteboard.general.string = model.report }
        }
    }
}
