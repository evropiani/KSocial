import SwiftUI
import UIKit

/** A running batch: who's next, how far along, and anything that went wrong. */
struct BatchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.ks) private var c
    @State private var copied = false

    var body: some View {
        let runner = model.batch
        NavigationStack {
            ScrollView {
                if let job = runner.job {
                    VStack(spacing: 20) {
                        progress(job, runner)
                        status(job, runner)
                        if !runner.failures.isEmpty {
                            failures(runner)
                            if !runner.isActive { copyDetails(job, runner) }
                        }
                        if runner.isActive {
                            Text("Keep KSocial open while it works. The screen stays on; if you leave the app, iOS pauses it and it carries on when you're back.")
                                .font(.footnote)
                                .foregroundStyle(c.ink3)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(20)
                }
            }
            .background(c.background.ignoresSafeArea())
            .navigationTitle(title(runner))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if runner.isActive {
                        Button("Stop", role: .destructive) { runner.stop() }
                            .foregroundStyle(c.danger)
                    } else {
                        Button("Done") { runner.dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(runner.isActive)
        .presentationDetents([.medium, .large])
        .onChange(of: runner.state) { _, state in
            switch state {
            case .finished: Haptics.success()
            case .stopped: Haptics.warning()
            default: break
            }
        }
    }

    private func title(_ runner: BatchRunner) -> String {
        guard let job = runner.job else { return "" }
        switch runner.state {
        case .working, .waiting, .idle: return job.action.progressTitle
        case .finished: return "Done"
        case .stopped: return "Stopped"
        }
    }

    private func progress(_ job: BatchRunner.Job, _ runner: BatchRunner) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().stroke(c.sand, lineWidth: 10)
                Circle()
                    .trim(from: 0, to: runner.fraction)
                    .stroke(c.accent, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: runner.fraction)
                VStack(spacing: 2) {
                    Text(runner.done.count.formatted())
                        .font(.largeTitle.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(c.ink)
                    Text("of \(job.users.count.formatted())")
                        .font(.subheadline)
                        .foregroundStyle(c.ink2)
                }
            }
            .frame(width: 140, height: 140)
            Text("\(job.action.pastTense) \(runner.done.count.formatted()) of \(job.users.count.formatted())")
                .font(.headline)
                .foregroundStyle(c.ink)
                .monospacedDigit()
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private func status(_ job: BatchRunner.Job, _ runner: BatchRunner) -> some View {
        switch runner.state {
        case .working:
            if let user = runner.current {
                HStack(spacing: 12) {
                    Avatar(url: user.avatarURL, name: user.username.isEmpty ? user.title : user.username, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.title).font(.subheadline.weight(.semibold)).foregroundStyle(c.ink).lineLimit(1)
                        Text(user.handle).font(.footnote).foregroundStyle(c.ink3).lineLimit(1)
                    }
                    Spacer()
                    ProgressView()
                }
                .ksCard(c, padding: 12)
            }
        case .waiting(let until):
            HStack(spacing: 8) {
                Image(systemName: "hourglass")
                    .foregroundStyle(c.accent)
                Text("Next in ")
                    .foregroundStyle(c.ink2)
                if until > Date() {
                    Text(timerInterval: Date()...until, countsDown: true)
                        .monospacedDigit()
                        .foregroundStyle(c.ink)
                }
                Spacer()
                Text(model.preferences.safety.title + " pace")
                    .font(.footnote)
                    .foregroundStyle(c.ink3)
            }
            .font(.subheadline.weight(.medium))
            .ksCard(c, padding: 12)
        case .finished:
            VStack(spacing: 10) {
                Banner(systemImage: "checkmark.circle.fill", title: "All done",
                       message: "\(job.action.pastTense) \(runner.done.count.formatted()). The lists are already up to date.",
                       tone: .info)
                if job.leftForTomorrow > 0 {
                    Banner(systemImage: "calendar", title: "\(job.leftForTomorrow.formatted()) left for tomorrow",
                           message: "They were left out to stay within today's limit of \(model.preferences.safety.policy.dailyLimit.formatted()).",
                           tone: .info)
                }
            }
        case .stopped(let reason):
            Banner(systemImage: "exclamationmark.triangle.fill", title: "Stopped", message: reason)
        case .idle:
            EmptyView()
        }
    }

    /** What went wrong and the platform's answers, ready to paste into a message. */
    private func copyDetails(_ job: BatchRunner.Job, _ runner: BatchRunner) -> some View {
        Button {
            var lines = ["\(job.action.progressTitle) on \(job.platform.name): \(runner.done.count) of \(job.users.count) done."]
            if case .stopped(let reason) = runner.state { lines.append("Stopped: \(reason)") }
            lines += runner.failures.map { "\($0.user.handle): \($0.message)" }
            lines.append("")
            lines.append(RequestLog.shared.text(appVersion: Bundle.main.versionString))
            UIPasteboard.general.string = lines.joined(separator: "\n")
            copied = true
            Haptics.success()
        } label: {
            Label(copied ? "Copied" : "Copy details", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(SecondaryButtonStyle())
    }

    private func failures(_ runner: BatchRunner) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Didn't work for \(runner.failures.count.formatted())")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(c.ink)
            ForEach(runner.failures) { failure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.user.handle).font(.footnote.weight(.semibold)).foregroundStyle(c.ink)
                    Text(failure.message).font(.caption).foregroundStyle(c.ink3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ksCard(c, padding: 14)
    }
}
