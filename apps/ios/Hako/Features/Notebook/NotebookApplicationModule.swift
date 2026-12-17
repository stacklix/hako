import SwiftUI

enum NotebookApplicationModule {
    static let module = HakoApplicationModule(
        application: .notebook, category: .life, subtitle: "对话记录 · 持续整理 · Markdown", icon: .asset("NotebookIcon"),
        gitHub: .notebook, destination: { AnyView(NotebookView()) }
    )
}
