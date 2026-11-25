import SwiftUI
import UniformTypeIdentifiers

/**
 * Loads the lists from a data download (Instagram's "Download your
 * information", X's archive). Works without signing in.
 */
struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.ks) private var c
    @Environment(\.dismiss) private var dismiss

    @State private var platform: Platform = .instagram
    @State private var username = ""
    @State private var picking = false
    @State private var problem: String?
    @State private var prepared = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Platform", selection: $platform) {
                        ForEach(Platform.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .listRowBackground(c.elevated)
                } header: {
                    Text("Your account")
                } footer: {
                    Text("The download doesn't say whose it is. If this account is already in KSocial, the lists go to it.")
                }
                Section("Getting the files") {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(c.onAccent)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(c.accent))
                            Text(step).font(.subheadline).foregroundStyle(c.ink)
                        }
                        .listRowBackground(c.elevated)
                    }
                }
                Section {
                    Button {
                        picking = true
                    } label: {
                        Label("Choose files…", systemImage: "folder")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .ksPage(c)
            .navigationTitle("Import a data download")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json, .javaScript, .plainText, .data], allowsMultipleSelection: true) { result in
                handle(result)
            }
            .alert("Couldn't import", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
            .onAppear {
                guard !prepared else { return }
                prepared = true
                if let account = model.selectedAccount {
                    platform = account.platform
                    username = account.username
                }
            }
        }
    }

    private var steps: [String] {
        switch platform {
        case .instagram:
            return [
                "In Instagram: Settings → Accounts Center → Your information and permissions → Download your information.",
                "Choose Some of your information → Followers and following, then Download to device, format JSON.",
                "When Instagram's email arrives, download the ZIP and tap it in Files to unzip it.",
                "Choose followers_1.json (and followers_2.json… if there are more) and following.json from connections/followers_and_following.",
            ]
        case .x:
            return [
                "On x.com: Settings → Your account → Download an archive of your data.",
                "When X says it's ready (it can take a day), download the ZIP and tap it in Files to unzip it.",
                "Choose follower.js and following.js from the data folder.",
                "The archive only has account ids; names fill in once you sign in and sync.",
            ]
        }
    }

    private func handle(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            problem = error.localizedDescription
        case .success(let urls):
            var files: [(name: String, data: Data)] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    problem = "\(url.lastPathComponent) couldn't be read."
                    return
                }
                files.append((url.lastPathComponent, data))
            }
            do {
                try model.importData(platform: platform, username: username, files: files)
                Haptics.success()
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
