import SwiftUI
import UIKit

struct AppIconView: View {
    private enum Choice: String, CaseIterable {
        case standard = "default"
        case colorful

        var title: String {
            switch self {
            case .standard: "Default"
            case .colorful: "Colorful"
            }
        }

        var name: String? {
            switch self {
            case .standard: nil
            case .colorful: "SharedLinks-Colorful-A"
            }
        }

        var preview: String {
            switch self {
            case .standard: "AppIconDefaultPreview"
            case .colorful: "AppIconColorfulPreview"
            }
        }
    }

    @State private var selection = Choice.allCases.first {
        $0.name == UIApplication.shared.alternateIconName
    } ?? .standard
    @State private var changing = false
    @State private var failure: String?

    var body: some View {
        List(Choice.allCases, id: \.self) { choice in
            Button {
                changeIcon(to: choice)
            } label: {
                HStack(spacing: 12) {
                    Image(choice.preview)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 48, height: 48)
                        .accessibilityHidden(true)
                    Text(choice.title)
                        .foregroundStyle(.primary)
                    Spacer()
                    if selection == choice {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selection == choice ? .isSelected : [])
            .accessibilityIdentifier("appIcon.\(choice.rawValue)")
        }
        .disabled(changing)
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .failureAlert($failure)
    }

    private func changeIcon(to choice: Choice) {
        guard !changing, selection != choice else { return }
        changing = true
        Task {
            defer { changing = false }
            do {
                try await UIApplication.shared.setAlternateIconName(choice.name)
                selection = choice
            } catch {
                failure = "The app icon couldn't be changed. Try again."
            }
        }
    }
}
