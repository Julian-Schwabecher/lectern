# How the app and the account server talk, version 1

The server is Supabase with our own tables and functions. The Mac encrypts everything before it is sent. Change this page before changing either side.

## Rules

- Off by default: without an account the app never calls the server.
- The server never gets the key, a recovery key or anything readable: no titles, classes, file names, kinds of record or names of Macs.
- The app reaches the records only through the functions below. The tables themselves are closed to `anon` and `authenticated`, and row-level security is on as a second barrier.
- Every function takes the person from the token (`auth.uid()`), never from an argument.

## Signing in

Supabase Auth, with a six-digit code by email and no password: ask for a code, verify it, refresh the token, sign out. Asking for a code gives the same answer whether or not the address has an account. The Mac keeps the tokens in its Keychain.

## What is stored

**`account`**, one row per person: `user_id` (deleted with the user), `epoch` (UUID, new after every reset), `key_check` (bytes, lets a Mac tell whether a recovery key is the right one), `last_seq`, `bytes_used`, `created_at`.

**`record`**, primary key `(user_id, id)`:

| Column | |
|---|---|
| `id` | 64 lowercase hex characters: an HMAC the Mac makes from its key and the thing's own id. Two Macs get the same one for the same lecture |
| `rev` | 1 for the first version, then one more for each change |
| `seq` | the person's counter at the last change. Unique per person |
| `write_id` | UUID of the write that made this version |
| `deleted` | true for a deletion. `body` is null then, and the row stays, so that other Macs learn of it |
| `body` | the encrypted bytes, at most 8 MiB |
| `updated_at` | server time |

What kind of record it is, and which version of the format, is inside `body`.

## Functions

Bytes travel as base64. All of them return JSON.

| Function | Does |
|---|---|
| `hello()` | `{protocol: 1, epoch, key_check, last_seq, bytes_used, bytes_allowed}`. `epoch` and `key_check` are null before `start_account` |
| `start_account(key_check)` | Makes the row. If there is one already, it changes nothing and returns `{status: "exists"}`, so that two Macs can't both make a key |
| `put(epoch, id, base_rev, write_id, deleted, body)` | Saves one record. `base_rev` is the version the change is based on, 0 for a new one |
| `changes(epoch, after_seq, max_count)` | Records with a higher `seq`, in that order, and `more: true/false`. Stops at `max_count` or about 8 MiB, but always returns at least one if there is one |
| `reset_account(epoch, new_key_check)` | For a lost key: deletes all records and makes a new epoch, in one transaction |
| `delete_account()` | Deletes the person, their sessions, the account row and all records, in one transaction |

`put` answers with one of these:

- `{status: "saved", rev, seq}`
- the same again when that `write_id` made the current version. A Mac that lost the answer can safely repeat the call
- `{status: "conflict", rev, seq}` when `base_rev` isn't the current version. Nothing is changed
- `{status: "too_big"}`, `{status: "full"}` or `{status: "wrong_epoch"}`. Nothing is changed

`put` locks the person's `account` row first, then takes the next `seq`. A Mac that has read up to a number can therefore never miss a lower one that is committed later.

`changes` and `reset_account` can also answer `wrong_epoch`. A Mac that gets it stops syncing and tells the person. It deletes nothing.

## Limits to begin with

1 GiB per person, 8 MiB per record, and a limit on calls per person and on codes per address and per IP address. They are settings, not constants in the code.

## Answers in full

Settled while the server was built:

- `start_account` → `{status: "started", epoch}`. `reset_account` → `{status: "reset", epoch}`. `delete_account` → `{status: "deleted"}`. `changes` → `{status: "ok", records, more}`.
- Before `start_account`, the functions `put`, `changes` and `reset_account` answer `wrong_epoch`.
- After a reset, `seq` starts again at 1.
- A `conflict` about a record that isn't there has `rev` 0 and `seq` 0.
- 401 means signed out. 429 comes with `Retry-After`. 403 with `not_allowed` means the server doesn't take this Mac.
- Every request has the header `apikey`.

## After `wrong_epoch`

The Mac calls `hello` again and tries its key on `key_check`.

- **The key fits:** the server was restored from a backup, which gives everyone a new `epoch` with the same `key_check`. The Mac reads everything again from `seq` 0 and keeps what it remembers. A record with a lower `rev` than the Mac remembers is usually an older version: the Mac sends its own again, and repeats its deletions. But another Mac may have changed the record since the restore, so `rev` alone doesn't decide. The Mac compares `write_id`s with those it remembers, and keeps both versions when it can't tell. Nothing on the Mac is deleted or replaced by an older version.
- **It doesn't:** another Mac has reset the account. This Mac stops and asks for the new recovery key.

## Sealing

AES-GCM with CryptoKit. The person's key is 32 random bytes, and separate keys for ids, for `key_check` and for records are derived from it with HKDF. Each version of a record gets a random key of its own, which is stored with it, locked with the person's key. The record's `id` and `rev` are authenticated with it, so the server can't swap records or pass one version off as another.

Two more things the app doesn't take the server's word for:

- **Deletions.** The app sends a deletion as a normal record with a sealed body that says so (`"deleted": true` in the header). The server's own `deleted` stays false, and a record that comes with `deleted: true` counts as damaged: nothing on the Mac is deleted for it.
- **Old versions.** Within one epoch a `rev` that isn't higher than the one the Mac remembers, with another `write_id`, counts as damaged too. This protects against a server that is broken, not fully against one that lies: it can claim to have been restored from a backup, which is what a new epoch or a lower `last_seq` says, and then the rules above apply. It can't read or make up anything that way, but it can bring back an old version.

## Errors of the server

A body `{code, message}` with: 401 `signed_out` or `wrong_apikey`, 403 `wrong_code` or `not_allowed`, 413 for a request that is too big, 429 `too_many_requests` with `Retry-After`, 503 `unavailable`. 502, 503 and 504 mean: try again later.
