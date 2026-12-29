// Photos held on this Mac: the bar that says there are some, wherever the window is, and
// the page that shows what they are, where they will go, and how sending them is getting on.

import SwiftUI

/// "12 JPEGs and 40 RAW photos".
func heldKinds(pictures: Int, raws: Int) -> String {
    var parts: [String] = []
    if pictures > 0 { parts.append(plural(pictures, "JPEG")) }
    if raws > 0 { parts.append(plural(raws, "RAW photo")) }
    return parts.joined(separator: " and ")
}

/// Under the card picker, as long as something is held (or was just sent).
struct HeldBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var progress: ProgressState

    private var title: String {
        if model.delivering {
            guard let p = progress.value, p.pictures.total + p.raws.total > 0 else { return "Sending held photos…" }
            return "Sending held photos: \(p.pictures.done + p.raws.done) of \(p.pictures.total + p.raws.total)"
        }
        let o = model.heldOverview
        let words = heldKinds(pictures: o.toImmich, raws: o.toLibrary)
        return (words.isEmpty ? plural(model.heldCount, "photo") : words) + " held on this Mac"
    }

    private var detail: String {
        if model.delivering {
            guard let p = progress.value, let left = p.secondsLeft else { return "To the server" }
            return formatDuration(left) + " left"
        }
        return model.heldPlan
    }

    var body: some View {
        if model.phase == .importing {
            EmptyView()
        } else if model.heldCount > 0 || model.delivering {
            bar(symbol: "tray.full", tint: Theme.info, title: title, detail: detail) {
                Button("Review") { model.showHeld() }.hf(.secondary, .small)
                if model.delivering {
                    Button("Stop") { model.stopDelivering() }.hf(.secondary, .small).disabled(progress.stopping)
                } else {
                    Button("Send Now") { model.sendHeld() }.hf(.primary, .small).disabled(!model.canDeliver)
                }
            }
        } else if let note = model.deliveryNote {
            bar(symbol: "checkmark", tint: Theme.positive, title: note, detail: "Nothing is held on this Mac any more.") {
                Button("Dismiss") { model.deliveryNote = nil }.hf(.ghost, .small)
            }
        }
    }

    private func bar<Buttons: View>(symbol: String, tint: Color, title: String, detail: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1)
                    Text(detail).font(.system(size: 12)).foregroundColor(Theme.text2).lineLimit(1).truncationMode(.tail).help(detail)
                }
                Spacer(minLength: 12)
                buttons()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(tint.opacity(0.09))
            Hairline()
        }
    }
}

/// The held photos themselves: waiting, being sent, or just sent.
struct HeldView: View {
    @ObservedObject var model: AppModel

    private var backTitle: String { model.source == nil ? "Back" : "Back to \(model.sourceName)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    model.closeHeld()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                        Text(backTitle)
                    }
                }
                .hf(.ghost, .small)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            if model.delivering {
                ProgressPanel(state: model.delivery) { model.stopDelivering() }
            } else if let summary = model.deliverySummary {
                sent(summary)
            } else {
                waiting
            }
            Hairline()
            FileTable(
                destinations: model.delivering || model.deliverySummary != nil ? [] : model.heldOverview.destinations, rows: model.heldRows,
                favorites: model.settings.favorites)
        }
    }

    @ViewBuilder private var waiting: some View {
        let o = model.heldOverview
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                Text(model.heldCount == 0 ? "Nothing is held on this Mac" : "\(plural(model.heldCount, "photo")) held on this Mac")
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                if model.heldCount > 0 {
                    HStack(spacing: 8) {
                        Button("Show in Finder") { model.revealHeld() }.hf(.secondary, .large)
                        if o.toImmich > 0 && o.toLibrary > 0 {
                            Button("Send JPEGs Only") { model.sendHeld(onlyPictures: true) }
                                .hf(.secondary, .large)
                                .disabled(!model.canDeliver)
                                .help("Uploads the JPEGs to Immich now; the RAW photos stay held")
                        }
                        Button("Send All Now") { model.sendHeld() }
                            .hf(.primary, .large)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!model.canDeliver)
                    }
                    .fixedSize()
                }
            }
            if model.heldCount > 0 {
                HStack(spacing: 6) {
                    if o.toImmich > 0 { Chip(text: "\(plural(o.toImmich, "JPEG")) for Immich", symbol: "photo", tint: Theme.text) }
                    if o.toLibrary > 0 { Chip(text: "\(o.toLibrary) RAW for the library", symbol: "folder", tint: Theme.text) }
                    if o.bytes > 0 { Chip(text: formatBytes(o.bytes)) }
                }
                line("clock", Theme.text3, model.heldPlan)
                if let problem = model.deliveryProblem {
                    line("exclamationmark.triangle.fill", Theme.critical, "Last try: \(problem)")
                }
            } else {
                line("info.circle", Theme.text3, "Photos you hold wait here until they are sent to the server.")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    private func headline(_ s: ImportSummary) -> (title: String, symbol: String, tint: Color) {
        let sent = s.count(.imported) + s.count(.uploaded) + s.count(.present)
        if model.heldCount == 0 { return ("All held photos are on the server", "checkmark.circle.fill", Theme.positive) }
        if sent == 0 { return ("The held photos couldn't be sent", "exclamationmark.triangle.fill", Theme.critical) }
        if model.deliveryProblem == nil && !s.stopped { return ("\(plural(sent, "photo")) sent, \(model.heldCount) still held", "checkmark.circle.fill", Theme.positive) }
        return ("\(plural(sent, "photo")) sent, \(model.heldCount) still held", "exclamationmark.triangle.fill", Theme.critical)
    }

    @ViewBuilder private func sent(_ s: ImportSummary) -> some View {
        let head = headline(s)
        let pictures = s.count(.uploaded)
        let raws = s.count(.imported)
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: head.symbol, tint: head.tint, size: 44)
            VStack(alignment: .leading, spacing: 8) {
                Text(head.title).font(.system(size: 20, weight: .semibold))
                if pictures > 0 { line("checkmark.circle.fill", Theme.positive, "\(plural(pictures, "JPEG")) uploaded to Immich") }
                if raws > 0 { line("checkmark.circle.fill", Theme.positive, "\(plural(raws, "RAW photo")) copied to the library and checked") }
                if s.count(.present) > 0 { line("checkmark.circle", Theme.text3, "\(s.count(.present)) already there") }
                if let problem = model.deliveryProblem { line("exclamationmark.triangle.fill", Theme.critical, problem) }
                if model.heldCount > 0 { line("clock", Theme.text3, "What is still held is safe on this Mac. \(model.heldPlan)") }
                if let speeds = s.speeds { line("speedometer", Theme.text3, speeds) }
                HStack(spacing: 8) {
                    Button("Done") { model.closeHeld() }.hf(.primary).keyboardShortcut(.defaultAction)
                    if model.heldCount > 0 {
                        Button("Send the Rest") { model.sendHeld() }.hf().disabled(!model.canDeliver)
                    }
                    Spacer(minLength: 8)
                    Button("Show Log") { model.openLog() }.hf(.ghost)
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    private func line(_ symbol: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundColor(tint).frame(width: 18)
            Text(text).font(.system(size: 12.5)).foregroundColor(Theme.text2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
