// swift-tools-version:5.5
// HGhub 的 iOS 原生插件。与官方 Tauri 插件相同：cargo build 时由 src-tauri/build.rs
// 经 swift-rs 编成静态库并入 Rust，Xcode 工程里不出现 Swift。
// Tauri 模块来自 tauri crate 的 mobile/ios-api，路径由 build.rs 注入。

import PackageDescription

guard let tauri = ProcessInfo.processInfo.environment["HGHUB_TAURI_SWIFT_API"] else {
  fatalError("HGHUB_TAURI_SWIFT_API 未设置：请通过 cargo 或 tauri 构建，它由 src-tauri/build.rs 注入")
}

let package = Package(
  name: "hghub-ios",
  platforms: [
    .iOS(.v15),
  ],
  products: [
    .library(
      name: "hghub-ios",
      type: .static,
      targets: ["HghubIos"])
  ],
  dependencies: [
    .package(name: "Tauri", path: tauri)
  ],
  targets: [
    .target(
      name: "HghubIos",
      dependencies: [.byName(name: "Tauri")],
      path: "Sources")
  ]
)
