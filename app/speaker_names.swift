// A speaker's name in the open transcript is a link. Clicking it asks for another name, which goes into every file of the
// lecture. The pipeline saves it (edit_lecture() in transcribe_meetings.py), so that the accurate pass keeps it.
import Cocoa

/// What the pipeline says about an edit. `problem` is for the person who made it, and empty when it is saved.
struct EditAnswer {
    var ok = false
    /// Where the lecture is now: it can have got another name since it was opened.
    var json: URL?
    var problem = ""
}

/// One edit of an open transcript, as edit_lecture() takes it: what to do, which turn, and what the page showed there, so
/// that nothing is changed that was written again in the meantime.
func editRequest(_ kind: String, _ doc: TranscriptDoc, _ turn: TranscriptTurn, _ more: [String: Any] = [:]) -> [String: Any] {
    var request: [String: Any] = ["do": kind, "turn": turn.index,
                                  "seen": ["start": turn.start, "end": turn.end, "speaker": turn.speaker, "text": turn.stored]]
    if !doc.id.isEmpty { request["id"] = doc.id }
    return request.merging(more) { _, new in new }
}

/// Save one edit to every file of a lecture. `done` is called on the main thread.
func saveEdit(_ json: URL, _ request: [String: Any], done: @escaping (EditAnswer) -> Void) {
    let input = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
    DispatchQueue.global(qos: .userInitiated).async {
        let said = runTransferPython(["--edit", json.path], input: input)
        let last = said.output.split(separator: "\n").last.map { Data($0.utf8) } ?? Data()
        let reply = (try? JSONSerialization.jsonObject(with: last)) as? [String: Any] ?? [:]
        var answer = EditAnswer(ok: reply["ok"] as? Bool ?? false)
        answer.json = (reply["path"] as? String).map { URL(fileURLWithPath: $0) }
        if !answer.ok {
            switch reply["why"] as? String {
            case "changed": answer.problem = "This transcript was written again while it was open. Close this, look at the new text and try again."
            case "gone": answer.problem = "This lecture is no longer there."
            case "busy": answer.problem = "Lectern is saving this lecture at the moment. Try again in a minute."
            case "refused": answer.problem = reply["say"] as? String ?? "That can't be saved."
            default: answer.problem = "Not saved: " + (reply["say"] as? String ?? (said.error.isEmpty ? "the pipeline gave no answer" : said.error))
            }
        }
        DispatchQueue.main.async { done(answer) }
    }
}

extension TranscriptDoc {
    /// Lectern's own labels of the voices that have the same name as this turn's, apart from its own.
    func namesakes(_ turn: TranscriptTurn) -> [String] {
        var found: [String] = []
        for t in turns where t.speaker == turn.speaker && t.own != turn.own && !found.contains(t.own) { found.append(t.own) }
        return found
    }
}

/// The small window at a speaker's name: the name, and a way back to Lectern's own label.
final class SpeakerNameEditor: NSViewController, NSTextFieldDelegate {
    let field = NSTextField()
    let save = NSButton(title: "Save", target: nil, action: nil)
    let reset = NSButton(title: "", target: nil, action: nil)
    let both = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let problem = NSTextField(wrappingLabelWithString: "")
    private let turn: TranscriptTurn
    private let namesakes: [String]
    /// The new name, empty for Lectern's own label, and whether the others with this name get it too.
    private let onSave: (String, Bool) -> Void

    init(_ turn: TranscriptTurn, namesakes: [String], onSave: @escaping (String, Bool) -> Void) {
        self.turn = turn
        self.namesakes = namesakes
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let title = NSTextField(labelWithString: "Who is \(turn.speaker)?")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        let about = NSTextField(wrappingLabelWithString: "The name changes everywhere in this lecture, and only in this one.")
        about.font = .systemFont(ofSize: 11)
        about.textColor = .secondaryLabelColor
        field.stringValue = turn.label.isEmpty ? "" : turn.speaker
        field.placeholderString = turn.own
        field.setAccessibilityLabel("Name")
        field.delegate = self
        problem.font = .systemFont(ofSize: 11)
        problem.textColor = .systemRed
        problem.isHidden = true
        both.title = "Also \(namesakes.formatted(.list(type: .and))), with the same name"
        both.font = .systemFont(ofSize: 11)
        both.state = .on
        both.isHidden = namesakes.isEmpty
        reset.title = "Use “\(turn.own)”"
        reset.isHidden = turn.label.isEmpty
        reset.target = self
        reset.action = #selector(resetClicked)
        save.keyEquivalent = "\r"
        save.target = self
        save.action = #selector(saveClicked)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [reset, gap, save])
        let stack = NSStackView(views: [title, field, both, about, problem, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view = stack
        NSLayoutConstraint.activate([stack.widthAnchor.constraint(equalToConstant: 290)]
            + [title, field, both, about, problem].map { $0.widthAnchor.constraint(lessThanOrEqualToConstant: 262) }
            + [field, about, problem, buttons].map { $0.widthAnchor.constraint(equalToConstant: 262) })
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ note: Notification) {
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Emptied, the name goes. That is nothing to save where there is none.
        save.isEnabled = !typed.isEmpty || !turn.label.isEmpty
    }

    @objc private func saveClicked() { send(field.stringValue) }
    @objc private func resetClicked() { send("") }

    private func send(_ name: String) {
        for control in [field, save, reset, both] as [NSControl] { control.isEnabled = false }
        problem.isHidden = true
        onSave(name, !namesakes.isEmpty && both.state == .on)
    }

    /// It was not saved. What was typed stays.
    func failed(_ why: String) {
        for control in [field, save, reset, both] as [NSControl] { control.isEnabled = true }
        problem.stringValue = why
        problem.isHidden = false
        view.window?.makeFirstResponder(field)
    }
}
