// swift-tools-version:5.9
import PackageDescription

// ใช้รันเทสต์ส่วนที่ไม่ผูกกับ iOS เท่านั้น ตัวแอปสร้างจาก project.yml
let package = Package(
    name: "Core",
    targets: [
        .target(name: "Core", path: "Sources/Core"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
    ]
)
