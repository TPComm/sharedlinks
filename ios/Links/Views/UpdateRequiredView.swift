import LinksKit
import SwiftUI

struct UpdateRequiredView: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false
    let storeURL: URL?

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer()
                    BrandMarkIcon(size: 104)
                        .shadow(color: .black.opacity(0.12), radius: 16, y: 8)
                    Text("Update Links")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("This version of Links is no longer supported. Update to the latest version to continue.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let storeURL {
                        Link(destination: storeURL) {
                            Text("Update on the App Store")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button {
                        checking = true
                        Task {
                            defer { checking = false }
                            await model.retryAfterUpdateCheck()
                        }
                    } label: {
                        Group {
                            if checking {
                                ProgressView()
                                    .accessibilityLabel("Checking for an update")
                            } else {
                                Text("Try Again")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(checking)
                    if let error = model.updateCheckError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .padding(24)
                .frame(minHeight: proxy.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { SignInBackground() }
    }
}
