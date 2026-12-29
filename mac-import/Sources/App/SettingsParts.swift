// What the settings are made of. Every setting is a row on a card: its name, and at most
// a sentence or two about it, on the left; its value on the right, in line with all the
// others. Whatever can be typed in or changed is in a field that looks like one.

import SwiftUI

enum SettingsMetrics {
    /// Fields for text all have this width, so their edges line up down the page.
    static let field: CGFloat = 270
    /// And those for a number this one.
    static let number: CGFloat = 116
    static let fieldHeight: CGFloat = 28
}

/// A pane: its cards, one under the other.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 26)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A heading, and the card with its rows.
struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.text).padding(.leading, 2)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card()
        }
    }
}

/// One setting. `active` false: it does nothing just now (its switch is off), so it is dimmed.
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String?
    let active: Bool
    @ViewBuilder var control: () -> Control

    init(_ title: String, _ detail: String? = nil, active: Bool = true, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.active = active
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13)).foregroundColor(Theme.text)
                if let detail = detail {
                    Text(detail).font(.system(size: 12)).foregroundColor(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .opacity(active ? 1 : 0.45)
        .disabled(!active)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

struct ToggleRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, detail) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

/// The box around a value that can be changed; its edge lights up while it is being typed in.
struct FieldBox: ViewModifier {
    let width: CGFloat
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
        return content
            .font(.system(size: 13))
            .foregroundColor(Theme.text)
            .padding(.horizontal, 9)
            .frame(width: width, height: SettingsMetrics.fieldHeight)
            .background(Theme.field)
            .clipShape(shape)
            .overlay { shape.strokeBorder(focused ? Theme.accent : Theme.fieldBorder, lineWidth: focused ? 1.5 : 1) }
    }
}

struct ValueField: View {
    let name: String
    @Binding var text: String
    var prompt = ""
    var secret = false
    var width = SettingsMetrics.field
    @FocusState private var focused: Bool

    init(_ name: String, text: Binding<String>, prompt: String = "", secret: Bool = false, width: CGFloat = SettingsMetrics.field) {
        self.name = name
        _text = text
        self.prompt = prompt
        self.secret = secret
        self.width = width
    }

    var body: some View {
        Group {
            if secret {
                SecureField(name, text: $text, prompt: Text(prompt))
            } else {
                TextField(name, text: $text, prompt: Text(prompt))
            }
        }
        .labelsHidden()
        .textFieldStyle(.plain)
        .focused($focused)
        .modifier(FieldBox(width: width, focused: focused))
    }
}

/// A number with its unit inside the field: "5 MB/s".
struct NumberField: View {
    let name: String
    @Binding var value: Double
    let unit: String
    @FocusState private var focused: Bool

    init(_ name: String, value: Binding<Double>, unit: String) {
        self.name = name
        _value = value
        self.unit = unit
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(name, value: $value, format: .number)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .focused($focused)
            Text(unit).font(.system(size: 12)).foregroundColor(Theme.text2).fixedSize()
        }
        .modifier(FieldBox(width: SettingsMetrics.number, focused: focused))
    }
}

/// A small whole number, with a button on either side of it.
struct CountField: View {
    let name: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    init(_ name: String, value: Binding<Int>, in range: ClosedRange<Int>) {
        self.name = name
        _value = value
        self.range = range
    }

    private func step(_ symbol: String, _ by: Int) -> some View {
        Button {
            value = min(max(value + by, range.lowerBound), range.upperBound)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: SettingsMetrics.fieldHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(range.contains(value + by) ? Theme.text : Theme.text3)
        .disabled(!range.contains(value + by))
        .accessibilityLabel(by < 0 ? "Fewer" : "More")
    }

    var body: some View {
        HStack(spacing: 0) {
            step("minus", -1)
            Text("\(value)").monospacedDigit().frame(maxWidth: .infinity)
            step("plus", 1)
        }
        .padding(.horizontal, -8)
        .modifier(FieldBox(width: SettingsMetrics.number))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// One of a few choices, in a field with a menu.
struct ChoiceField<Value: Hashable>: View {
    let name: String
    @Binding var selection: Value
    let choices: [(value: Value, title: String)]
    var width = SettingsMetrics.field

    init(_ name: String, selection: Binding<Value>, choices: [(value: Value, title: String)], width: CGFloat = SettingsMetrics.field) {
        self.name = name
        _selection = selection
        self.choices = choices
        self.width = width
    }

    private var current: String { choices.first { $0.value == selection }?.title ?? "" }

    var body: some View {
        Menu {
            ForEach(choices.indices, id: \.self) { i in
                Button {
                    selection = choices[i].value
                } label: {
                    if choices[i].value == selection {
                        Label(choices[i].title, systemImage: "checkmark")
                    } else {
                        Text(choices[i].title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(current).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundColor(Theme.text2)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .modifier(FieldBox(width: width))
        .accessibilityLabel(name)
        .accessibilityValue(current)
    }
}

/// A folder: where it is, and the button that changes or shows it.
struct FolderValue: View {
    let path: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(path.isEmpty ? "Not chosen" : (path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 13))
                .foregroundColor(path.isEmpty ? Theme.critical : Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: SettingsMetrics.field, alignment: .trailing)
                .textSelection(.enabled)
                .help(path)
            Button(button, action: action).hf(.secondary, .small)
        }
    }
}

/// Tries a server, and says how that went.
struct TestRow: View {
    @ObservedObject var model: AppModel
    let name: String
    let detail: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let result = model.tests[name]
        let passed = (result ?? "").hasPrefix("✓")
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Test the connection").font(.system(size: 13)).foregroundColor(Theme.text)
                    Text(result ?? detail)
                        .font(.system(size: 12))
                        .foregroundColor(result == nil ? Theme.text2 : (passed ? Theme.positive : Theme.negative))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.testing.contains(name) { ProgressView().controlSize(.small) }
                Button("Test") { action() }
                    .hf(.secondary, .small)
                    .disabled(!enabled || model.testing.contains(name))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
        }
    }
}

/// A line across a card that isn't a setting: something to know, or to do something about.
struct SettingsNote<Trailing: View>: View {
    let text: String
    let warning: Bool
    @ViewBuilder var trailing: () -> Trailing

    init(_ text: String, warning: Bool = false, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text
        self.warning = warning
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(warning ? Theme.critical : Theme.text3)
            Text(text).font(.system(size: 12)).foregroundColor(warning ? Theme.text : Theme.text2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

extension SettingsNote where Trailing == EmptyView {
    init(_ text: String, warning: Bool = false) {
        self.init(text, warning: warning) { EmptyView() }
    }
}
