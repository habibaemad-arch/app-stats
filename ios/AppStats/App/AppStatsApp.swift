import SwiftUI
import WidgetKit

@main
struct AppStatsApp: App {
    @StateObject private var model = StatsViewModel()
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model)
        }
    }
}

@MainActor
final class StatsViewModel: ObservableObject {
    @Published var file: StatsFile?
    @Published var error: String?
    @Published var loading = false
    @Published var hasPassphrase = Keychain.read() != nil

    func refresh() async {
        guard let pass = Keychain.read() else { hasPassphrase = false; return }
        loading = true
        defer { loading = false }
        do {
            file = try await StatsLoader.fetch(passphrase: pass)
            error = nil
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Checks the passphrase against the published file before saving it.
    func setPassphrase(_ p: String) async -> String? {
        do {
            file = try await StatsLoader.fetch(passphrase: p)
            Keychain.save(p)
            hasPassphrase = true
            error = nil
            WidgetCenter.shared.reloadAllTimelines()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func forget() {
        Keychain.delete()
        file = nil
        hasPassphrase = false
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct RootView: View {
    @EnvironmentObject var model: StatsViewModel
    var body: some View {
        if model.hasPassphrase {
            DashboardView()
        } else {
            SetupView()
        }
    }
}
