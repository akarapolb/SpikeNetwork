import SwiftUI

/// The Spike Connect geometric mark (dark tile with teal bolt/shield motif).
struct SpikeMarkView: View {
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(SpikeColor.markBg)
            Image(systemName: "bolt.shield.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(SpikeColor.mark)
        }
        .frame(width: size, height: size)
    }
}

/// Neutral circle (person) or rounded square (group/agent) avatar with initials.
struct AvatarView: View {
    let text: String
    var size: CGFloat = 46
    var square: Bool = false
    var isAgent: Bool = false

    private var initials: String {
        let parts = text
            .split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" })
            .prefix(2)
            .compactMap { $0.first.map { String($0).uppercased() } }
        let joined = parts.joined()
        return joined.isEmpty ? "?" : joined
    }

    var body: some View {
        ZStack {
            if square || isAgent {
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(SpikeColor.avatarBg)
            } else {
                Circle()
                    .fill(SpikeColor.avatarBg)
            }

            if isAgent {
                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(SpikeColor.avatarText)
            } else {
                Text(initials)
                    .font(SpikeFont.semibold(size * 0.36))
                    .foregroundStyle(SpikeColor.avatarText)
            }
        }
        .frame(width: size, height: size)
    }
}

struct VerifiedBadge: View {
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: size))
            .foregroundStyle(SpikeColor.teal)
    }
}

enum SpikeTagKind {
    case neutral, amber, red, teal
}

struct SpikeTag: View {
    let text: String
    var kind: SpikeTagKind = .neutral

    private var colors: (fg: Color, bg: Color) {
        switch kind {
        case .neutral: return (SpikeColor.avatarText, SpikeColor.avatarBg)
        case .amber: return (SpikeColor.amberText, SpikeColor.amberBg)
        case .red: return (SpikeColor.redText, SpikeColor.redBg)
        case .teal: return (SpikeColor.teal, SpikeColor.teal.opacity(0.14))
        }
    }

    var body: some View {
        Text(text)
            .font(SpikeFont.semibold(11))
            .foregroundStyle(colors.fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(colors.bg))
    }
}

struct SpikePrimaryButton: View {
    let title: String
    var icon: String? = nil
    var disabled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .semibold))
                }
                Text(title)
                    .font(SpikeFont.semibold(16))
            }
            .foregroundStyle(SpikeColor.onAccent)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 52)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SpikeColor.accent.opacity(disabled ? 0.38 : 1.0))
            )
        }
        .disabled(disabled)
        .buttonStyle(.plain)
    }
}

struct SpikeOutlineButton: View {
    let title: String
    var icon: String? = nil
    var danger: Bool = false
    var small: Bool = false
    var disabled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: small ? 13 : 15, weight: .medium))
                }
                Text(title)
                    .font(small ? SpikeFont.semibold(13) : SpikeFont.medium(15))
            }
            .foregroundStyle((danger ? SpikeColor.danger : SpikeColor.text).opacity(disabled ? 0.45 : 1.0))
            .frame(maxWidth: small ? nil : .infinity)
            .frame(minHeight: small ? 36 : 48)
            .padding(.horizontal, small ? 12 : 16)
            .background(
                RoundedRectangle(cornerRadius: small ? 10 : 14, style: .continuous)
                    .fill(SpikeColor.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: small ? 10 : 14, style: .continuous)
                            .stroke(SpikeColor.borderStrong, lineWidth: 1)
                    )
            )
        }
        .disabled(disabled)
        .buttonStyle(.plain)
    }
}

/// Renders a Rust `qr_matrix` (`{size, rows}`) natively with crisp pixel edges.
struct QRMatrixView: View {
    let matrix: QRMatrix

    var body: some View {
        Canvas { ctx, size in
            let n = max(matrix.size, 1)
            let quiet = 2
            let total = n + quiet * 2
            let cell = min(size.width, size.height) / CGFloat(total)
            let originX = (size.width - cell * CGFloat(total)) / 2
            let originY = (size.height - cell * CGFloat(total)) / 2

            ctx.fill(
                Path(CGRect(x: originX, y: originY, width: cell * CGFloat(total), height: cell * CGFloat(total))),
                with: .color(.white)
            )

            for (r, row) in matrix.rows.enumerated() {
                for (c, ch) in row.enumerated() where ch == "1" {
                    let rect = CGRect(
                        x: originX + CGFloat(c + quiet) * cell,
                        y: originY + CGFloat(r + quiet) * cell,
                        width: ceil(cell),
                        height: ceil(cell)
                    )
                    ctx.fill(Path(rect), with: .color(.black))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SpikeColor.border, lineWidth: 1)
        )
    }
}

struct NoticeToast: View {
    let text: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(SpikeFont.medium(13.5))
                .foregroundStyle(SpikeColor.onAccent)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(SpikeColor.onAccent.opacity(0.8))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SpikeColor.accent)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        )
        .padding(.horizontal, 16)
    }
}

/// Privacy shield shown in the iOS app switcher when `scenePhase == .inactive`.
struct AppSwitcherCoverView: View {
    var body: some View {
        ZStack {
            SpikeColor.bg.ignoresSafeArea()
            VStack(spacing: 14) {
                SpikeMarkView(size: 72)
                Text("Spike Connect")
                    .font(SpikeFont.semibold(20))
                    .foregroundStyle(SpikeColor.text)
            }
        }
    }
}
