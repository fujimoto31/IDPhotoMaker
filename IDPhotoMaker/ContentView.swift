import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = PhotoCaptureViewModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    photoPreview
                    actionButtons
                    statusView
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .navigationTitle("ID Photo Maker")
            .task {
                await viewModel.restoreGoogleSession()
            }
            .sheet(isPresented: $viewModel.isShowingCamera) {
                CameraView(sourceType: .camera) { image in
                    viewModel.handleCapturedImage(image)
                } onCancel: {
                    viewModel.cancelCamera()
                }
                .ignoresSafeArea()
            }
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 12) {
            Button {
                viewModel.openCamera()
            } label: {
                Label("Capture Photo", systemImage: "camera.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
                viewModel.uploadPreparedPhoto()
            } label: {
                Label("Upload", systemImage: "icloud.and.arrow.up.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!viewModel.canUpload)
        }
    }

    @ViewBuilder
    private var photoPreview: some View {
        if let croppedImage = viewModel.croppedImage {
            VStack(spacing: 12) {
                Image(uiImage: croppedImage)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(width: 160, height: 160)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                    }

                Text("160 x 160 JPEG")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.square")
                    .font(.system(size: 54, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 160, height: 160)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                Text("No Photo")
                    .font(.headline)

                Text("Capture a face photo to create a 160 x 160 ID image.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    private var statusView: some View {
        Text(viewModel.state.message)
            .font(.callout)
            .foregroundStyle(statusColor)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("status-message")
    }

    private var statusColor: Color {
        if case .failed = viewModel.state {
            return .red
        }

        return .secondary
    }
}

#Preview {
    ContentView()
}
