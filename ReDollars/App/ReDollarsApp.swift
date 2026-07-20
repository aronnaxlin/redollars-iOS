import SwiftUI

@main
struct ReDollarsApp: App {

    /// ⚠️ WS 与仓库挂在 App 级，**不随任何视图生命周期销毁**（`SPIKE.md` §3 坑 6）。
    @State private var store = ChatStore()

    var body: some Scene {
        WindowGroup {
            ChatScreen(store: store)
                .task {
                    await store.start()
                }
        }
    }
}
