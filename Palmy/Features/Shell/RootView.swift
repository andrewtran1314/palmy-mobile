import SwiftUI

/// App shell: section content + hidden drawer + bottom capture dock.
struct RootView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var section: AppSection = .today
    @State private var drawerOpen = false
    @State private var viewModel: DrawerViewModel?

    var body: some View {
        ZStack(alignment: .leading) {
            // section content
            NavigationStack {
                ZStack(alignment: .bottom) {
                    PalmyTheme.bg.ignoresSafeArea()
                    VStack(spacing: 0) {
                        SectionHeader(section: section) { openDrawer() }
                        EmptyStateView(section: section)
                    }
                    CaptureDock()
                        .padding(.horizontal, PalmyTheme.Spacing.md)
                        .padding(.bottom, 26)
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .offset(x: drawerOpen ? 24 : 0)

            if drawerOpen {
                PalmyTheme.fg.opacity(0.3).ignoresSafeArea()
                    .onTapGesture { closeDrawer() }
                    .transition(.opacity)
            }

            if drawerOpen {
                DrawerView(selected: section, counts: viewModel?.counts ?? [:]) { s in
                    section = s
                    closeDrawer()
                }
                .transition(.move(edge: .leading))
                .gesture(
                    DragGesture().onEnded { v in
                        if v.translation.width < -40 { closeDrawer() }
                    }
                )
            }
        }
        .animation(PalmyTheme.spring, value: drawerOpen)
        .gesture(edgeDrag)
        .task {
            if viewModel == nil {
                let vm = DrawerViewModel(db: env.db)
                viewModel = vm
                await vm.refresh()
            }
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-PalmyOpenDrawer") {
                drawerOpen = true
            }
        }
    }

    private var edgeDrag: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { v in
                if !drawerOpen, v.startLocation.x < 24, v.translation.width > 40 {
                    openDrawer()
                }
            }
    }

    private func openDrawer() {
        drawerOpen = true
        Task { await viewModel?.refresh() }
    }

    private func closeDrawer() { drawerOpen = false }
}
