import SwiftUI

struct SetupView: View {
    @EnvironmentObject var model: StatsViewModel
    @State private var pass = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "chart.line.uptrend.xyaxis.circle.fill")
                .font(.system(size: 72)).foregroundStyle(.tint)
            Text("App Stats").font(.largeTitle.bold())
            Text("Enter the passphrase you set for the stats job. It is kept in this iPhone's Keychain.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            SecureField("Passphrase", text: $pass)
                .textContentType(.password)
                .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            if let message { Text(message).foregroundStyle(.red).font(.footnote) }
            Button {
                busy = true
                Task {
                    message = await model.setPassphrase(pass)
                    busy = false
                }
            } label: {
                Group { if busy { ProgressView() } else { Text("Unlock") } }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(pass.count < 12 || busy)
            Spacer(); Spacer()
        }
        .padding(28)
    }
}
