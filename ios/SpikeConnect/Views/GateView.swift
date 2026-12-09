import SwiftUI

struct GateView: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ObservedObject var model: AppModel

    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var enableBiometry = KeychainLock.isAvailable
    @State private var showPassphraseForm = false
    @State private var didPromptBiometry = false
    @State private var showRestoreBackup = false

    private var isCreating: Bool { model.status == .new }
    private var canUseBioUnlock: Bool { !isCreating && model.biometryEnabled && !showPassphraseForm }
    private var isCompactLandscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ScrollView {
            if isCompactLandscape {
                // Side-by-side landscape layout for compact-height phones
                HStack(alignment: .center, spacing: 28) {
                    VStack(spacing: 12) {
                        SpikeMarkView(size: 56)
                        Text(isCreating ? "Spike Connect" : "Unlock Spike")
                            .font(SpikeFont.semibold(24))
                            .foregroundStyle(SpikeColor.text)
                        Text(isCreating
                             ? "End-to-end encrypted messaging for people, AI agents and devices."
                             : (canUseBioUnlock ? "Look at your iPhone." : "Enter your passphrase to decrypt local state."))
                            .font(SpikeFont.regular(13.5))
                            .foregroundStyle(SpikeColor.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: 260)

                    Group {
                        if canUseBioUnlock {
                            biometricUnlockActions
                        } else if isCreating {
                            createIdentityForm
                        } else {
                            passphraseUnlockForm
                        }
                    }
                    .frame(maxWidth: 380)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 24) {
                    Spacer(minLength: 32)

                    SpikeMarkView(size: 68)

                    if canUseBioUnlock {
                        biometricUnlockContent
                    } else if isCreating {
                        createIdentityContent
                    } else {
                        passphraseUnlockContent
                    }

                    Spacer(minLength: 24)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
        }
        .background(SpikeColor.bg.ignoresSafeArea())
        .sheet(isPresented: $showRestoreBackup) {
            BackupRestoreSheet(model: model)
        }
        .task {
            if canUseBioUnlock && !didPromptBiometry {
                didPromptBiometry = true
                await model.unlockWithBiometry()
            }
        }
    }

    private var biometricUnlockContent: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Text("Unlock Spike")
                    .font(SpikeFont.semibold(28))
                    .foregroundStyle(SpikeColor.text)
                Text("Look at your iPhone.")
                    .font(SpikeFont.regular(15))
                    .foregroundStyle(SpikeColor.muted)
            }
            biometricUnlockActions
                .padding(.top, 12)
        }
    }

    private var biometricUnlockActions: some View {
        VStack(spacing: 12) {
            SpikePrimaryButton(
                title: "Unlock with \(KeychainLock.biometryLabel)",
                icon: KeychainLock.biometryIcon,
                disabled: model.busy
            ) {
                Task { await model.unlockWithBiometry() }
            }

            Button("Use passphrase instead") {
                withAnimation { showPassphraseForm = true }
            }
            .font(SpikeFont.medium(14))
            .foregroundStyle(SpikeColor.avatarText)
            .padding(.vertical, 8)
        }
    }

    private var createIdentityContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 6) {
                Text("Spike Connect")
                    .font(SpikeFont.semibold(28))
                    .foregroundStyle(SpikeColor.text)
                Text("End-to-end encrypted messaging for people, AI agents and devices.")
                    .font(SpikeFont.regular(14.5))
                    .foregroundStyle(SpikeColor.muted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)

            createIdentityForm
        }
    }

    private var createIdentityForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Choose a passphrase")
                    .font(SpikeFont.medium(14))
                    .foregroundStyle(SpikeColor.text)
                SecureField("At least 10 characters", text: $passphrase)
                    .textContentType(.newPassword)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SpikeColor.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )
                    )
                if !isCompactLandscape {
                    Text("Encrypts your keys, contacts and message history on this device.")
                        .font(SpikeFont.regular(12.5))
                        .foregroundStyle(SpikeColor.muted)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Repeat passphrase")
                    .font(SpikeFont.medium(14))
                    .foregroundStyle(SpikeColor.text)
                SecureField("Type it again", text: $confirmPassphrase)
                    .textContentType(.newPassword)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SpikeColor.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )
                    )
            }

            if KeychainLock.isAvailable {
                Toggle(isOn: $enableBiometry) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unlock with \(KeychainLock.biometryLabel)")
                            .font(SpikeFont.medium(14))
                            .foregroundStyle(SpikeColor.text)
                        if !isCompactLandscape {
                            Text("Kept on this device only (never synced to iCloud).")
                                .font(SpikeFont.regular(12.5))
                                .foregroundStyle(SpikeColor.muted)
                        }
                    }
                }
                .tint(SpikeColor.teal)
                .padding(.vertical, 2)
            }

            let valid = passphrase.count >= 10 && passphrase == confirmPassphrase
            SpikePrimaryButton(
                title: model.busy ? "Creating identity…" : "Create identity",
                disabled: !valid || model.busy
            ) {
                let p = passphrase
                let bio = enableBiometry
                passphrase = ""
                confirmPassphrase = ""
                model.run {
                    try await model.createIdentity(passphrase: p, enableBiometry: bio)
                }
            }

            SpikeOutlineButton(title: "Restore from backup", icon: "arrow.counterclockwise") {
                showRestoreBackup = true
            }
        }
    }

    private var passphraseUnlockContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 6) {
                Text("Unlock Spike")
                    .font(SpikeFont.semibold(28))
                    .foregroundStyle(SpikeColor.text)
                Text("Enter your passphrase to decrypt local state.")
                    .font(SpikeFont.regular(14.5))
                    .foregroundStyle(SpikeColor.muted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)

            passphraseUnlockForm
        }
    }

    private var passphraseUnlockForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Passphrase")
                    .font(SpikeFont.medium(14))
                    .foregroundStyle(SpikeColor.text)
                SecureField("Your passphrase", text: $passphrase)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .onSubmit(submitUnlock)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SpikeColor.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SpikeColor.borderStrong, lineWidth: 1)
                            )
                    )
            }

            if KeychainLock.isAvailable && !model.biometryEnabled {
                Toggle("Enable \(KeychainLock.biometryLabel) after unlocking", isOn: $enableBiometry)
                    .font(SpikeFont.regular(14))
                    .tint(SpikeColor.teal)
            }

            SpikePrimaryButton(
                title: model.busy ? "Unlocking…" : "Unlock",
                disabled: passphrase.isEmpty || model.busy,
                action: submitUnlock
            )

            if model.biometryEnabled {
                Button("Use \(KeychainLock.biometryLabel)") {
                    showPassphraseForm = false
                    Task { await model.unlockWithBiometry() }
                }
                .font(SpikeFont.medium(14))
                .foregroundStyle(SpikeColor.avatarText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
        }
    }

    private func submitUnlock() {
        guard !passphrase.isEmpty, !model.busy else { return }
        let p = passphrase
        let bio = enableBiometry && !model.biometryEnabled
        passphrase = ""
        model.run {
            try await model.unlock(passphrase: p, enableBiometry: bio)
        }
    }
}
