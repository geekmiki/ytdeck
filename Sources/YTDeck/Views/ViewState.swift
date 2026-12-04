import SwiftUI

/// `@State` is a compiler macro in the current SDK and its plugin only ships with full Xcode.
/// Building with the Command Line Tools alone, we reach the underlying property wrapper
/// through this alias instead. Use `@ViewState` wherever you'd write `@State`.
typealias ViewState<Value> = SwiftUI.State<Value>
