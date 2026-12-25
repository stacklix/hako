import SwiftUI
import UIKit

struct ExpenseAmountInput: View {
    let title: String
    @Binding var calculator: ExpenseCalculator
    @Binding var amountFocused: Bool
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .largeTitle) private var amountLineHeight: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline).layoutPriority(1)
                Spacer(minLength: 0)
                if let formula = calculator.history {
                    Text(formula + " =").font(.caption.monospacedDigit()).lineLimit(1).truncationMode(.head)
                }
            }.foregroundStyle(.secondary)
            HStack {
                Text("¥").font(.title2)
                ExpenseAmountField(calculator: $calculator, focused: $amountFocused, title: title)
                    .frame(height: max(44, amountLineHeight))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HakoStyle.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle()).hakoFormInputFocusRegion(enabled: enabled)
        .simultaneousGesture(TapGesture().onEnded { if enabled { amountFocused = true } })
    }
}

/// A real text field keeps the system selection, clipboard and keyboard dismissal gestures.
struct ExpenseAmountField: UIViewRepresentable {
    @Binding var calculator: ExpenseCalculator
    @Binding var focused: Bool
    @Environment(\.isEnabled) private var enabled

    let title: String

    func makeUIView(context: Context) -> Field { Field(owner: self) }

    func updateUIView(_ field: Field, context: Context) {
        field.owner = self
        field.isEnabled = enabled
        field.refresh()
        if (enabled && focused) != field.isFirstResponder {
            field.syncFocus()
        }
    }

    final class Field: UITextField, UITextFieldDelegate {
        var owner: ExpenseAmountField
        private let pad = ExpenseNumberPad()

        init(owner: ExpenseAmountField) {
            self.owner = owner
            super.init(frame: .zero)
            accessibilityLabel = owner.title
            placeholder = "0.00"
            font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(
                for: .monospacedDigitSystemFont(ofSize: 34, weight: .semibold))
            adjustsFontForContentSizeCategory = true
            adjustsFontSizeToFitWidth = true
            minimumFontSize = 22
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            setContentHuggingPriority(.defaultLow, for: .horizontal)
            tintColor = .systemTeal
            autocorrectionType = .no
            spellCheckingType = .no
            smartDashesType = .no
            smartInsertDeleteType = .no
            inputView = pad
            delegate = self
            pad.press = { [weak self] in self?.press($0) }
        }

        required init?(coder: NSCoder) { return nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { syncFocus() }
        }

        func syncFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                if isEnabled && owner.focused {
                    if !isFirstResponder { becomeFirstResponder() }
                } else if isFirstResponder {
                    resignFirstResponder()
                }
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            owner.focused = true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            owner.focused = false
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            press("hide")
            return false
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange,
                       replacementString string: String) -> Bool {
            if string == "=" { press("=") }
            else { replace(string, range: range) }
            return false
        }

        private func press(_ key: String) {
            guard isEnabled, isFirstResponder else { return }
            var model = owner.calculator
            switch key {
            case "AC":
                model.clear()
            case "=", "hide":
                if key == "hide" && model.expression.isEmpty { resignFirstResponder(); return }
                let success = model.settle()
                owner.calculator = model
                refresh(cursor: success ? model.expression.count : nil)
                if success && key == "hide" { resignFirstResponder() }
                return
            default:
                guard let range = selectedTextRange else { return }
                let start = offset(from: beginningOfDocument, to: range.start)
                let count = offset(from: range.start, to: range.end)
                replace(key == "delete" ? "" : key, range: NSRange(location: start, length: count))
                return
            }
            owner.calculator = model
            refresh(cursor: 0)
        }

        private func replace(_ replacement: String, range: NSRange) {
            guard isEnabled else { return }
            var model = owner.calculator
            let position = model.edit(replacement, selection: range)
            owner.calculator = model
            refresh(cursor: position)
        }

        func refresh(cursor: Int? = nil) {
            accessibilityLabel = owner.title
            let model = owner.calculator
            if text != model.expression {
                let styled = NSMutableAttributedString(string: model.expression, attributes: [
                    .font: font ?? UIFont.preferredFont(forTextStyle: .largeTitle),
                    .foregroundColor: UIColor.label
                ])
                for (index, c) in model.expression.enumerated() where "+−×÷()".contains(c) {
                    styled.addAttribute(.foregroundColor, value: UIColor.systemTeal,
                                        range: NSRange(location: index, length: 1))
                }
                attributedText = styled
            }
            if let cursor, let p = position(from: beginningOfDocument, offset: cursor) {
                selectedTextRange = textRange(from: p, to: p)
            }
            pad.update(model)
        }
    }
}

private final class ExpenseNumberPad: UIInputView {
    var press: ((String) -> Void)?
    private let preview = UILabel()
    private let rows = UIStackView()
    private let accent = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.21, green: 0.84, blue: 0.84, alpha: 1)
        : UIColor(red: 0.0, green: 0.44, blue: 0.46, alpha: 1) }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 390, height: 350), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        backgroundColor = .secondarySystemBackground
        let hide = UIButton(type: .system)
        hide.setImage(UIImage(systemName: "keyboard.chevron.compact.down"), for: .normal)
        hide.tintColor = .secondaryLabel
        hide.accessibilityLabel = "收起键盘"
        hide.addAction(UIAction { [weak self] _ in self?.press?("hide") }, for: .touchUpInside)
        preview.font = .preferredFont(forTextStyle: .subheadline)
        preview.adjustsFontForContentSizeCategory = true
        preview.adjustsFontSizeToFitWidth = true
        preview.minimumScaleFactor = 0.7
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = UIStackView(arrangedSubviews: [preview, hide])
        bar.isLayoutMarginsRelativeArrangement = true
        bar.directionalLayoutMargins = .init(top: 0, leading: 9, bottom: 0, trailing: 0)
        rows.axis = .vertical
        rows.distribution = .fillEqually
        rows.spacing = 7
        rows.semanticContentAttribute = .forceLeftToRight
        for keys in [["AC", "(", ")", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"],
                     ["1", "2", "3", "+"], ["0", ".", "delete", "="]] {
            let line = UIStackView(arrangedSubviews: keys.map { button($0) })
            line.semanticContentAttribute = .forceLeftToRight
            line.distribution = .fillEqually
            line.spacing = 7
            rows.addArrangedSubview(line)
        }
        for view in [bar, rows] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 9),
                view.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -9)
            ])
        }
        NSLayoutConstraint.activate([
            hide.widthAnchor.constraint(equalToConstant: 46),
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 44),
            rows.topAnchor.constraint(equalTo: bar.bottomAnchor),
            rows.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -9)
        ])
    }

    required init?(coder: NSCoder) { return nil }

    override var intrinsicContentSize: CGSize {
        let height: CGFloat = traitCollection.verticalSizeClass == .compact ? 228 : 341
        return CGSize(width: UIView.noIntrinsicMetric, height: height + safeAreaInsets.bottom)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        invalidateIntrinsicContentSize()
    }

    private func button(_ key: String) -> UIButton {
        let labels = ["AC": "清空", "(": "左括号", ")": "右括号", "÷": "除", "×": "乘",
                      "−": "减", "+": "加", ".": "小数点", "delete": "退格", "=": "等于"]
        let button = UIButton(type: .system)
        let isOp = ["÷", "×", "−", "+"].contains(key)
        let auxiliary = ["AC", "(", ")"].contains(key)
        button.accessibilityLabel = labels[key] ?? key
        if key == "delete" {
            button.setImage(UIImage(systemName: "delete.left"), for: .normal)
        } else {
            button.setTitle(key, for: .normal)
        }
        button.titleLabel?.font = .systemFont(ofSize: auxiliary ? 21 : (isOp || key == "=" ? 29 : 25), weight: .medium)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.75
        button.tintColor = key == "=" ? .systemBackground : (isOp ? accent : .label)
        button.setTitleColor(button.tintColor, for: .normal)
        button.backgroundColor = key == "=" ? accent : (isOp ? accent.withAlphaComponent(0.14) :
            (auxiliary ? .tertiarySystemFill : .tertiarySystemBackground))
        button.layer.cornerRadius = 12
        button.layer.cornerCurve = .continuous
        button.addAction(UIAction { [weak self] _ in self?.press?(key) }, for: .touchUpInside)
        return button
    }

    func update(_ model: ExpenseCalculator) {
        preview.textColor = .secondaryLabel
        if let error = model.notice {
            preview.text = error.rawValue
            preview.textColor = .systemRed
        } else if model.expression.isEmpty {
            preview.text = "输入金额或算式"
        } else if model.settled {
            preview.text = "可继续计算"
        } else {
            switch model.evaluation {
            case .failure(let issue):
                preview.text = issue.rawValue
                if issue != .number && issue != .closing { preview.textColor = .systemRed }
            case .success(let amount):
                let value = NSMutableAttributedString(string: "试算金额  ")
                value.append(NSAttributedString(string: "¥ " + ExpenseCalculator.display(amount), attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .medium),
                    .foregroundColor: UIColor.label
                ]))
                preview.attributedText = value
            }
        }
    }
}
