// Help → Report a problem… and Suggest something…: a form on GitHub, opened in the browser with a few facts filled in.
// Lectern sends nothing itself. The person reads the form there, and it is only public once they submit it.
import Cocoa

final class Feedback: NSObject {
    static let shared = Feedback()

    /// The names are those of the forms in .github/ISSUE_TEMPLATE.
    enum Form: String {
        case problem, idea
    }

    /// All that a form may be given. Nothing about a lecture, a class, a file, the person or the name of the Mac belongs here.
    struct Facts {
        var version = ""   // "0.0.20 (19)"
        var macOS = ""     // "27.3", as About This Mac has it
        var mac = ""       // "Apple M1 Max, 64 GB"

        static func ofThisMac() -> Facts {
            let info = Bundle.main.infoDictionary ?? [:]
            let short = info["CFBundleShortVersionString"] as? String ?? "", build = info["CFBundleVersion"] as? String ?? ""
            let os = ProcessInfo.processInfo.operatingSystemVersion
            return Facts(version: build.isEmpty ? short : "\(short) (\(build))",
                         macOS: "\(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : ""),
                         mac: "\(machineChip()), \(machineMemoryGB()) GB")
        }
    }

    static func link(_ form: Form, _ facts: Facts) -> URL {
        var fields = [("template", "\(form.rawValue).yml"), ("version", facts.version)]
        if form == .problem { fields += [("macos", facts.macOS), ("mac", facts.mac)] }
        // Stricter than URLComponents, which leaves a + as it is, and GitHub reads that as a space.
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = fields.filter { !$0.1.isEmpty }
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
        return URL(string: "https://github.com/Julian-Schwabecher/lectern/issues/new?\(query)")!
    }

    @objc func reportProblem() { open(.problem) }
    @objc func suggestSomething() { open(.idea) }

    private func open(_ form: Form) {
        let url = Feedback.link(form, .ofThisMac())
        guard stayingOutOfTheWay else { NSWorkspace.shared.open(url); return }
        // A test run opens no browser. It writes down what would have opened.
        guard let path = env["LECTERN_TEST_LINKS"] else { return }
        let before = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        try? (before + url.absoluteString + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// `--selftest-feedback <folder>`: picks the lines of the Help menu as a click does (LECTERN_TEST_LINKS gets the links), and
    /// writes help.txt, what the menu says, and odd.txt, links whose facts have characters that mean something in a link.
    static func selftest(_ folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let help = NSApp.helpMenu
        let lines = (help?.items ?? []).filter { !$0.isSeparatorItem }
        for line in lines where line.target === shared { help?.performActionForItem(at: help!.index(of: line)) }
        try? lines.map(\.title).joined(separator: "\n").write(to: folder.appendingPathComponent("help.txt"), atomically: true, encoding: .utf8)
        let odd = Facts(version: "1.0+2 (3)", macOS: "27 & 3=4", mac: "Puce é #1?/%20, 8 GB")
        try? [link(.problem, odd), link(.idea, odd), link(.problem, Facts())].map(\.absoluteString).joined(separator: "\n")
            .write(to: folder.appendingPathComponent("odd.txt"), atomically: true, encoding: .utf8)
    }
}
