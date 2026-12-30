// A recording from your iPhone or iPad on its way into the Inbox, and what has become of it since. See phone_link_types.swift.
import Foundation

/// The recordings folder at `root`.
func makePhoneShelf(root: URL) -> PhoneShelf { PhoneShelfFake(root) }

/// `--selftest-phone-inbox <folder>`
func phoneInboxSelftest(_ folder: URL) -> Int32 { 0 }
