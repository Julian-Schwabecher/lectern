// The optional Lectern account: the person's key, the recovery key as text, and sealing records. See account_types.swift
// and research_notes/accounts/protocol.md, "Sealing".
//
// A sealed record, format 1:
//
//   1 byte     1, the version of this layout
//   60 bytes   the record's own random key, locked with the person's key (AES-GCM: nonce 12, key 32, tag 16)
//   the rest   the contents, locked with that key (nonce 12, contents, tag 16)
//
// Both locks also cover the record's id and rev. The contents, once open:
//
//   1 byte     0 as they are, 1 compressed (raw deflate)
//   4 bytes    how long they are uncompressed
//   the rest   4 bytes with the length of the header, the header (JSON), the text as it is
//
// Numbers are big-endian. app/testbed/suites/account_client.py has fixed examples: what was sealed once has to open for good.
import Compression
import CryptoKit
import Foundation

/// The 32 random bytes that everything on the server is locked with. Never sent, and never printed.
struct AccountKey: AccountSealer, CustomStringConvertible, CustomReflectable {
    static let format = 1                      // the newest AccountItem.format this Lectern reads
    static let mostUnpacked = 64 << 20         // more than any lecture. A record that says it holds more is not opened

    private let key: SymmetricKey
    private let ids: SymmetricKey, checks: SymmetricKey, records: SymmetricKey

    var description: String { "AccountKey" }
    var customMirror: Mirror { Mirror(self, children: []) }

    /// A new key, for a new account.
    init() { self.init(SymmetricKey(size: .bits256)) }

    /// nil unless it is 32 bytes.
    init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.init(SymmetricKey(data: bytes))
    }

    private init(_ key: SymmetricKey) {
        func derived(_ what: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data("Lectern account 1".utf8), info: Data(what.utf8), outputByteCount: 32)
        }
        self.key = key
        ids = derived("ids")
        checks = derived("key check")
        records = derived("records")
    }

    var bytes: Data { key.withUnsafeBytes { Data($0) } }

    // MARK: ids and the check

    /// The same on every Mac with this key. A class name can be stored with é as one letter or as two: both give one id.
    func recordID(_ ref: AccountRef) -> String {
        let name = ref.kind.rawValue + "\0" + ref.id.precomposedStringWithCanonicalMapping
        return HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: ids).map { String(format: "%02x", $0) }.joined()
    }

    private static let checked = Data("Lectern".utf8)

    func keyCheck() throws -> Data { Data(HMAC<SHA256>.authenticationCode(for: Self.checked, using: checks)) }

    func fits(_ keyCheck: Data) -> Bool { HMAC<SHA256>.isValidAuthenticationCode(keyCheck, authenticating: Self.checked, using: checks) }

    // MARK: sealing

    private struct Header: Codable {
        var format: Int
        var kind: String
        var id: String
        var fields: [String: String]
        var rank: Int
        var deleted: Bool?         // only there when true
        var text: Bool             // false: the item has none, which is not the same as an empty one
    }

    private struct Format: Decodable { var format: Int }

    private static func bound(_ part: String, _ id: String, _ rev: Int64) -> Data {
        Data("Lectern \(part) 1 \(id) \(rev)".utf8)
    }

    func seal(_ item: AccountItem, rev: Int64) throws -> Data {
        try seal(item, rev: rev, with: SymmetricKey(size: .bits256), nonces: (AES.GCM.Nonce(), AES.GCM.Nonce()))
    }

    /// With the random parts given, for the fixed examples in the test. Everything else calls the one above.
    fileprivate func seal(_ item: AccountItem, rev: Int64, with own: SymmetricKey, nonces: (AES.GCM.Nonce, AES.GCM.Nonce)) throws -> Data {
        let id = recordID(item.ref)
        let contents = try Self.pack(item)
        guard let lock = try? AES.GCM.seal(own.withUnsafeBytes { Data($0) }, using: records, nonce: nonces.0,
                                           authenticating: Self.bound("key", id, rev)).combined,
              let locked = try? AES.GCM.seal(contents, using: own, nonce: nonces.1,
                                             authenticating: Self.bound("record", id, rev)).combined
        else { throw AccountError.other("A record could not be encrypted.") }
        return Data([1]) + lock + locked
    }

    func open(_ body: Data, id: String, rev: Int64) throws -> AccountItem {
        let body = Data(body)      // a slice does not start at 0
        guard let version = body.first, version > 0 else { throw AccountError.damaged }
        guard version == 1 else { throw AccountError.newer }
        guard body.count > 61,
              let lock = try? AES.GCM.SealedBox(combined: body[1..<61]),
              let own = try? AES.GCM.open(lock, using: records, authenticating: Self.bound("key", id, rev)),
              let locked = try? AES.GCM.SealedBox(combined: body[61...]),
              let contents = try? AES.GCM.open(locked, using: SymmetricKey(data: own), authenticating: Self.bound("record", id, rev))
        else { throw AccountError.damaged }
        let item = try Self.unpack(contents)
        guard recordID(item.ref) == id else { throw AccountError.damaged }
        return item
    }

    // MARK: packing

    private static func length(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
    private static func length(_ bytes: Data) -> Int { bytes.prefix(4).reduce(0) { $0 << 8 | Int($1) } }

    private static func pack(_ item: AccountItem) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let header = try? encoder.encode(Header(format: item.format, kind: item.ref.kind.rawValue, id: item.ref.id,
                                                      fields: item.fields, rank: item.rank, deleted: item.deleted ? true : nil,
                                                      text: item.text != nil))
        else { throw AccountError.other("A record could not be packed.") }
        let whole = length(header.count) + header + (item.text ?? Data())
        guard whole.count <= mostUnpacked else { throw AccountError.tooBig }
        // Only when it gets smaller: a buffer of its own size is too small for anything else.
        var small = Data(count: whole.count)
        let count = small.withUnsafeMutableBytes { out in
            whole.withUnsafeBytes { bytes in
                compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, out.count,
                                          bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
            }
        }
        let shrunk = whole.count >= 256 && count > 0 && count < whole.count      // below that it saves next to nothing
        return Data([shrunk ? 1 : 0]) + length(whole.count) + (shrunk ? small.prefix(count) : whole)
    }

    private static func unpack(_ contents: Data) throws -> AccountItem {
        let contents = Data(contents)
        guard contents.count > 5 else { throw AccountError.damaged }
        let size = length(contents[1..<5]), packed = Data(contents[5...])
        guard size >= 4, size <= mostUnpacked else { throw AccountError.damaged }
        let whole: Data
        switch contents[0] {
        case 0:
            whole = packed
        case 1:
            // One byte more than it says, so that a text that is longer is noticed. It never gets more room than that.
            var out = Data(count: size + 1)
            let count = out.withUnsafeMutableBytes { out in
                packed.withUnsafeBytes { bytes in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, out.count,
                                              bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
                }
            }
            whole = Data(out.prefix(count))
        default:
            throw AccountError.newer
        }
        guard whole.count == size else { throw AccountError.damaged }
        let end = 4 + length(whole)
        guard end <= whole.count else { throw AccountError.damaged }
        let json = Data(whole[4..<end]), text = Data(whole[end...])
        // The format first: a newer header may not be readable here at all.
        guard let format = (try? JSONDecoder().decode(Format.self, from: json))?.format, format > 0 else { throw AccountError.damaged }
        guard format <= Self.format else { throw AccountError.newer }
        guard let header = try? JSONDecoder().decode(Header.self, from: json), let kind = AccountRef.Kind(rawValue: header.kind),
              header.text || text.isEmpty
        else { throw AccountError.damaged }
        return AccountItem(format: format, ref: AccountRef(kind: kind, id: header.id), fields: header.fields,
                           text: header.text ? text : nil, rank: header.rank, deleted: header.deleted ?? false)
    }
}

// MARK: the recovery key

/// What is wrong with a recovery key that was typed. Says nothing about the key.
enum AccountKeyMistake: Error, Equatable, Sendable {
    case length(Int)               // letters and digits that were typed, instead of AccountKey.recoveryLength
    case character(group: Int)     // the first group, from 1, with something that no recovery key has
    case typing                    // the length is right, but at least one character is not
}

extension AccountKey {
    static let recoveryLength = 56
    /// Crockford's base 32. There is no I, L, O or U. I and L are read as 1, and O as 0.
    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// 14 groups of four: the key, and 3 bytes by which a typing mistake is noticed before the key is tried.
    var recoveryText: String {
        var text = "", bits = 0, held = 0
        for byte in bytes + Self.recoveryCheck(bytes) {
            bits = (bits << 8 | Int(byte)) & 0xFFFF
            held += 8
            while held >= 5 {
                held -= 5
                text.append(Self.letters[bits >> held & 31])
            }
        }
        return stride(from: 0, to: text.count, by: 4).map { String(text.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    /// Reads it as a person types or pastes it: lower case, spaces, line breaks and missing dashes are fine. Throws AccountKeyMistake.
    init(recovery typed: String) throws {
        // Notes and Mail turn a dash into another one.
        let typed = typed.uppercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && $0.properties.generalCategory != .dashPunctuation
                && $0.properties.generalCategory != .format && $0 != "\u{2212}"
        }
        var values: [UInt8] = []
        for (i, c) in typed.enumerated() {
            let letter: Character = c == "I" || c == "L" ? "1" : c == "O" ? "0" : Character(c)
            guard let value = Self.letters.firstIndex(of: letter) else { throw AccountKeyMistake.character(group: i / 4 + 1) }
            values.append(UInt8(value))
        }
        guard values.count == Self.recoveryLength else { throw AccountKeyMistake.length(values.count) }
        var all = Data(), bits = 0, held = 0
        for value in values {
            bits = (bits << 5 | Int(value)) & 0xFFFF
            held += 5
            if held >= 8 {
                held -= 8
                all.append(UInt8(bits >> held & 255))
            }
        }
        let key = Data(all.prefix(32))
        guard Data(all.suffix(3)) == Self.recoveryCheck(key), let made = AccountKey(bytes: key) else { throw AccountKeyMistake.typing }
        self = made
    }

    private static func recoveryCheck(_ key: Data) -> Data {
        Data(SHA256.hash(data: Data("Lectern recovery key 1".utf8) + key).prefix(3))
    }
}

// MARK: where it is kept

extension AccountKey {
    /// nil: this Mac has none. Throws when there may be one that can't be read now.
    static func stored(in secrets: AccountSecrets) throws -> AccountKey? {
        guard let bytes = try secrets.read(.key) else { return nil }
        guard let key = AccountKey(bytes: bytes) else { throw AccountError.other("The key of the account in the keychain is damaged.") }
        return key
    }

    func store(in secrets: AccountSecrets) throws { try secrets.write(.key, bytes) }
}

// MARK: for the test

extension AccountKey {
    /// Seals with a record key and nonces made of one byte each, to compare with the fixed example.
    func selftestSeal(_ item: AccountItem, rev: Int64) throws -> Data {
        try seal(item, rev: rev, with: SymmetricKey(data: Data(repeating: 0x11, count: 32)),
                 nonces: (AES.GCM.Nonce(data: Data(repeating: 0x22, count: 12)), AES.GCM.Nonce(data: Data(repeating: 0x33, count: 12))))
    }

    /// Seals contents that `seal` would never make: such as a few bytes that unpack to more than they say.
    func selftestSeal(contents: Data, ref: AccountRef, rev: Int64) throws -> Data {
        let own = SymmetricKey(size: .bits256), id = recordID(ref)
        return try Data([1]) + AES.GCM.seal(own.withUnsafeBytes { Data($0) }, using: records, authenticating: Self.bound("key", id, rev)).combined!
            + AES.GCM.seal(contents, using: own, authenticating: Self.bound("record", id, rev)).combined!
    }
}
