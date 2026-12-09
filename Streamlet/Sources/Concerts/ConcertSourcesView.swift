import StreamletFeeds
import SwiftUI

private typealias Look = ConcertsLook

/// The places where Streamlet reads concerts: Byte FM and the pages that the user adds.
struct ConcertSourcesView: View {
    @ObservedObject var store: ConcertStore
    let done: () -> Void

    @State private var address = ""
    @State private var city = ""
    @State private var addError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Concert Sources")
                    .font(.system(size: 17, weight: .bold))
                Text("Streamlet reads the concerts of these pages. Add the programme of a venue, or any page that lists concerts.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Look.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.sources) { source in
                        SourceRow(source: source, reading: store.readings[source.id], activity: activity(of: source),
                                  setEnabled: { store.setEnabled(source.id, $0) },
                                  rename: { store.renameSource(source.id, $0) },
                                  remove: source.kind == .byteFM ? nil : { store.removeSource(source.id) })
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(minHeight: 120)

            Rectangle().fill(Look.hairline).frame(height: 1)
            addForm
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Rectangle().fill(Look.hairline).frame(height: 1)

            HStack {
                Text("Pages without concert data are read by Apple Intelligence on this Mac. The first reading of a page can take some minutes.")
                    .font(.system(size: 11))
                    .foregroundColor(Look.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Done", action: done)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 520)
        .background(Look.background)
        .foregroundColor(Look.text)
        .environment(\.colorScheme, .dark)
        .onAppear { if city.isEmpty { city = store.city ?? "" } }
    }

    private func activity(of source: ConcertSource) -> (done: Int, total: Int)? {
        if case .readingSource(let id, _, let done, let total) = store.activity, id == source.id {
            return (done, total)
        }
        return nil
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a Page")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Look.secondary)
            HStack(spacing: 8) {
                field("Address, for example venue.com/programme", text: $address)
                    .frame(maxWidth: .infinity)
                field("City", text: $city)
                    .frame(width: 130)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let addError {
                Text(addError)
                    .font(.system(size: 11.5))
                    .foregroundColor(Look.danger)
            }
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt).foregroundColor(Look.tertiary))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Look.fill))
    }

    private func add() {
        addError = store.addSource(address, city: city)
        if addError == nil { address = "" }
    }
}

private struct SourceRow: View {
    let source: ConcertSource
    let reading: ConcertStore.SourceReading?
    let activity: (done: Int, total: Int)?
    let setEnabled: (Bool) -> Void
    let rename: (String) -> Void
    let remove: (() -> Void)?
    @State private var isHovering = false
    @State private var name = ""
    @FocusState private var isEditing: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { source.isEnabled }, set: setEnabled))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help(source.isEnabled ? "Turn off: the concerts of this page do not show" : "Turn on")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    nameField
                    if !source.city.isEmpty {
                        Text(source.city)
                            .font(.system(size: 12))
                            .foregroundColor(Look.tertiary)
                    }
                }
                status
                    .font(.system(size: 11.5))
                    .lineLimit(1)
            }
            .opacity(source.isEnabled ? 1 : 0.5)
            Spacer(minLength: 8)
            if isHovering {
                IconButton(systemName: "arrow.up.right", size: 11, isDim: true, help: "Open \(source.host)") {
                    NSWorkspace.shared.open(source.url)
                }
                if let remove {
                    IconButton(systemName: "trash", size: 11, isDim: true, help: "Remove this page", action: remove)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isHovering ? Look.hover : .clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }

    /// The name of the page: the name of its site, which the user can change
    @ViewBuilder private var nameField: some View {
        if source.kind == .byteFM {
            Text(source.name)
                .font(.system(size: 13.5, weight: .semibold))
        } else {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .semibold))
                .focused($isEditing)
                .fixedSize()
                .help("Click to change the name")
                .onAppear { name = source.name }
                .onChange(of: source.name) { new in if !isEditing { name = new } }
                .onChange(of: isEditing) { editing in if !editing { rename(name) } }
                .onSubmit { isEditing = false }
        }
    }

    @ViewBuilder private var status: some View {
        if let activity {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(activity.total > 0 ? "Reading… \(activity.done) of \(activity.total) parts" : "Reading…")
            }
            .foregroundColor(Look.secondary)
        } else if let error = reading?.error {
            Text(error).foregroundColor(Look.danger).help(error)
        } else if let reading, let loadedAt = reading.loadedAt {
            Text(statusText(reading, loadedAt)).foregroundColor(Look.tertiary)
        } else {
            Text("\(source.host) · \(source.isEnabled ? "waiting to be read" : "not read")").foregroundColor(Look.tertiary)
        }
    }

    /// "knusthamburg.de · 86 concerts · read 2 hours ago · not read to the end"
    private func statusText(_ reading: ConcertStore.SourceReading, _ loadedAt: Date) -> String {
        let count = reading.concerts.filter { $0.isUpcoming(from: ConcertStore.today) }.count
        var parts = [source.host, count == 1 ? "1 concert" : "\(count) concerts",
                     "read \(loadedAt.formatted(.relative(presentation: .named)))"]
        if reading.isCut { parts.append("not read to the end yet") }
        return parts.joined(separator: " · ")
    }
}
