import SwiftUI

/// SwiftUI's `State` property wrapper under another name.
///
/// In the macOS 27 SDK `@State` resolves to a macro whose plugin
/// (SwiftUIMacros) ships only with Xcode, so with the Command Line Tools
/// alone the app does not compile. Writing `@StateWrapper` uses the
/// property wrapper type directly and builds with either toolchain.
typealias StateWrapper<Value> = SwiftUI.State<Value>
