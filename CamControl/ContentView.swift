//
//  ContentView.swift
//
//  The main window shell: live preview (sized to the camera's aspect ratio), camera
//  picker row, the grouped control sections, and the footer.
//

import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showingResetAlert = false
    @State private var showingNewProfileAlert = false
    @State private var showingRenameProfileAlert = false
    @State private var showingDeleteProfileAlert = false
    @State private var profileNameDraft = ""
    /// Bottom edge of the camera picker row in window coordinates; the empty state starts below it.
    @State private var pickerRowBottom: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            previewArea
            Form {
                Section {
                    LabeledContent("Camera") { cameraPicker }
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                            pickerRowBottom = $0
                        }
                    if showsLivePreview, model.preview.formatOptions.count > 1 {
                        LabeledContent("Resolution") { formatPicker }
                    }
                    if model.showsControls {
                        LabeledContent("Profile") { profileControls }
                    }
                }
                if model.showsControls {
                    ControlSectionsView(model: model)
                }
            }
            .formStyle(.grouped)
            // The camera picker stays in its native Form card; the empty state floats centered in
            // the region below it (non-interactive, so the picker stays live).
            .overlay { emptyStateView }
            Divider()
            footer
        }
        // With `.windowResizability(.contentSize)` these bounds become the window's size limits:
        // fixed width, height resizable above the floor.
        .frame(minWidth: WindowMetrics.width, maxWidth: WindowMetrics.width,
               minHeight: WindowMetrics.minHeight, maxHeight: .infinity)
        .background(WindowAccessor())
        .task {
            await model.requestCameraAccessIfNeeded()
        }
        .onAppear {
            model.setPreviewActive(scenePhase == .active)
            DockPresence.mainWindowVisible(true)
        }
        .onDisappear {
            model.setPreviewActive(false)
            DockPresence.mainWindowVisible(false)
        }
        .onChange(of: scenePhase) { _, phase in
            model.setPreviewActive(phase == .active)
        }
        // A newly plugged camera can steal the selection while a confirmation alert is
        // up; dismiss them so an action can't land on a different camera than named.
        .onChange(of: model.selectedCameraID) {
            showingResetAlert = false
            showingNewProfileAlert = false
            showingRenameProfileAlert = false
            showingDeleteProfileAlert = false
        }
        .alert("New Profile", isPresented: $showingNewProfileAlert) {
            TextField("Profile name", text: $profileNameDraft)
            Button("Create") { model.createProfile(named: profileNameDraft) }
                .disabled(profileNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the current camera settings as a new profile.")
        }
        .alert("Rename Profile", isPresented: $showingRenameProfileAlert) {
            TextField("Profile name", text: $profileNameDraft)
            Button("Rename") {
                if let id = model.activeProfileID {
                    model.renameProfile(id, to: profileNameDraft)
                }
            }
            .disabled(profileNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete “\(model.activeProfile?.name ?? "")”?", isPresented: $showingDeleteProfileAlert) {
            Button("Delete", role: .destructive) {
                if let id = model.activeProfileID {
                    model.deleteProfile(id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the saved profile. The camera’s current settings won’t change.")
        }
    }

    // MARK: - Preview

    private var previewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.05))
            previewContent
        }
        // Explicit height so the Form below stays the flexible element: the content width
        // divided by the aspect ratio, capped so tall formats don't crowd out the controls.
        .frame(maxWidth: .infinity)
        .frame(height: min(Self.previewWidth / previewAspectRatio, Self.previewMaxHeight))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .padding([.top, .horizontal], Self.previewPadding)
    }

    private static let previewPadding: CGFloat = 14
    private static let previewWidth = WindowMetrics.width - 2 * previewPadding
    /// Fits 16:9 (299pt) through 4:3 (399pt); taller formats are letterboxed.
    private static let previewMaxHeight: CGFloat = 400

    /// The camera's aspect ratio while the live preview shows; 16:9 for placeholders or
    /// when the format is unknown.
    private var previewAspectRatio: CGFloat {
        if showsLivePreview, let ratio = model.preview.aspectRatio { return ratio }
        return 16.0 / 9.0
    }

    private var showsLivePreview: Bool {
        model.selectedCamera != nil && model.cameraAccess == .authorized
    }

    @ViewBuilder
    private var previewContent: some View {
        if model.selectedCamera == nil {
            placeholder(icon: "video.slash",
                        title: "No Camera Connected",
                        subtitle: "Connect a USB camera to begin")
        } else if model.cameraAccess == .denied {
            placeholder(icon: "lock.fill",
                        title: "Camera Access Needed",
                        subtitle: "Allow camera access in System Settings to see the preview") {
                Button("Open Privacy & Security") { openURL(Self.cameraPrivacySettingsURL) }
                    .padding(.top, 4)
            }
        } else if model.cameraAccess == .restricted {
            // Blocked by MDM or parental controls: nothing the user can change, so no link.
            placeholder(icon: "lock.fill",
                        title: "Camera Access Restricted",
                        subtitle: "Camera access is restricted on this Mac")
        } else if showsLivePreview {
            CameraPreview(session: model.preview.session)
        }
        // .notDetermined → black while the access prompt is in flight
    }

    /// System Settings › Privacy & Security › Camera, where the user can grant access.
    private static let cameraPrivacySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!

    private func placeholder(
        icon: String, title: LocalizedStringKey, subtitle: LocalizedStringKey,
        @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.45))
            action()
        }
        // The preview area is always dark, so render its controls in dark appearance.
        .environment(\.colorScheme, .dark)
        .padding()
        .multilineTextAlignment(.center)
    }

    // MARK: - Camera row

    private var cameraPicker: some View {
        Picker("", selection: selectionBinding) {
            if model.cameras.isEmpty {
                Text("No camera").tag(String?.none)
            }
            ForEach(model.cameras) { camera in
                Text(camera.name).tag(String?.some(camera.id))
            }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(model.cameras.isEmpty)
    }

    /// Resolution and frame rate of the live preview. Applies to the preview session only;
    /// other apps choose their own mode.
    private var formatPicker: some View {
        Picker("", selection: formatBinding) {
            ForEach(model.preview.formatOptions) { option in
                Text(verbatim: option.label).tag(Optional(option))
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var formatBinding: Binding<VideoFormatOption?> {
        Binding(
            get: { model.preview.activeFormat },
            set: { if let option = $0 { model.preview.selectFormat(option) } })
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { model.selectedCameraID },
            set: { model.selectedCameraID = $0 })
    }

    // MARK: - Profile row

    private var profileControls: some View {
        HStack(spacing: 6) {
            Picker("", selection: profileBinding) {
                Text("None").tag(UUID?.none)
                if !model.profiles.isEmpty {
                    Divider()
                    ForEach(model.profiles) { profile in
                        Text(profile.name).tag(UUID?.some(profile.id))
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(model.profiles.isEmpty)

            Button {
                profileNameDraft = ""
                showingNewProfileAlert = true
            } label: {
                Image(systemName: "plus")
            }
            .help("New Profile")

            if let active = model.activeProfile {
                Menu {
                    Button("Rename…") {
                        profileNameDraft = active.name
                        showingRenameProfileAlert = true
                    }
                    Button("Delete", role: .destructive) {
                        showingDeleteProfileAlert = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Profile Actions")
            }
        }
    }

    private var profileBinding: Binding<UUID?> {
        Binding(
            get: { model.activeProfileID },
            set: { model.selectProfile($0) })
    }

    // MARK: - Empty state (no adjustable settings)

    @ViewBuilder
    private var emptyStateView: some View {
        if let empty = model.emptyState {
            // A grouped Form has no reliable intrinsic height, so the picker row's measured
            // bottom edge marks where the free region below the card begins.
            GeometryReader { geo in
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: max(0, pickerRowBottom - geo.frame(in: .global).minY))
                    ContentUnavailableView {
                        Label { Text(empty.title) } icon: { Image(systemName: empty.systemImage) }
                    } description: {
                        Text(empty.description)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .scrollIndicators(.never)
                    .scrollDisabled(true)
                }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Footer (persistence: reapply toggle + reset)

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Reapply on connect", isOn: reapplyBinding).toggleStyle(.checkbox)
                .disabled(!model.showsControls)
            Spacer()
            Button("Reset to Defaults") { showingResetAlert = true }
                .disabled(!model.showsControls)
        }
        .padding(14)
        .alert("Reset \(model.selectedCamera?.name ?? "camera") to defaults?",
               isPresented: $showingResetAlert) {
            Button("Reset", role: .destructive) { model.resetToDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This resets all settings to the camera’s built-in defaults. This can’t be undone.")
        }
    }

    private var reapplyBinding: Binding<Bool> {
        Binding(
            get: { model.reapplyOnConnect },
            set: { model.setReapply($0) })
    }
}

#if DEBUG
#Preview("Controllable camera") {
    ContentView()
        .environment(AppModel.preview())
}

#Preview("Uncontrollable (built-in)") {
    ContentView()
        .environment(AppModel.preview(
            selected: PreviewFixtures.builtInCamera.id,
            controls: PreviewFixtures.unsupportedControls))
}

#Preview("Controllable, no controls") {
    ContentView()
        .environment(AppModel.preview(controls: PreviewFixtures.unsupportedControls))
}

#Preview("Partial support") {
    ContentView()
        .environment(AppModel.preview(controls: PreviewFixtures.partialControls))
}

#Preview("No camera") {
    ContentView()
        .environment(AppModel.preview(cameras: [], selected: nil, controls: []))
}

#Preview("Access denied") {
    ContentView()
        .environment(AppModel.preview(access: .denied))
}

#Preview("Access restricted") {
    ContentView()
        .environment(AppModel.preview(access: .restricted))
}
#endif
