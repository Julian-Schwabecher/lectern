// The text of each page of a PDF, read with PDFKit, which every Mac has. The argument is the file;
// stdout is {"pages": ["…", …]}, with "" for a page without text. A file that is no PDF, or one that asks
// for a password, is an error. Used to match a lecture to its slides (slides.py).
import Foundation
import PDFKit

func fail(_ why: String) -> Never {
    FileHandle.standardError.write(Data("\(why)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else { fail("usage: pdftext <file.pdf>") }
guard let doc = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1])) else { fail("This is not a PDF that can be read.") }
guard !doc.isLocked else { fail("This PDF needs a password.") }
// A page counts even when it can't be read: the markers name the pages by number. PDFKit puts U+FFFC where a picture is.
let pages = (0..<doc.pageCount).map { i in
    autoreleasepool { String(decoding: (doc.page(at: i)?.string ?? "").utf16.filter { $0 != 0xFFFC }, as: UTF16.self) }
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["pages": pages]))
