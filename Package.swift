// swift-tools-version:6.0
import PackageDescription
let package = Package(
  name: "Shotski",
  platforms: [.macOS(.v15)],
  targets: [
    .executableTarget(name: "Shotski", path: "Sources/Shotski",
      linkerSettings: [.linkedLibrary("sqlite3")])
  ],
  swiftLanguageModes: [.v5]
)
