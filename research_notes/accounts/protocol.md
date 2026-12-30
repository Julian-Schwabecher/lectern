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
