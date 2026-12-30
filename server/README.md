# The server for Lectern's accounts

Lectern works in full without an account. With one, a person's Macs keep their lectures in step through this server. The Mac encrypts everything before it leaves. The server stores encrypted bytes, never has a key, and can't read a title or a line of a transcript.

It is a self-hosted [Supabase](https://supabase.com/docs/guides/self-hosting/docker), with only the parts this needs:

| Service | What it does |
|---|---|
| `db` | Postgres, with the tables and the six functions in `migrations/` |
| `auth` | Signing in with a six-digit code by email. There are no passwords. |
| `rest` | PostgREST, which turns a request into a call of a function |
| `gateway` | The only door. It lets through what is listed below and nothing else, and limits requests per address. |
| `mail` | Mailpit. It catches every email, so none is ever sent to anyone. |

Storage, realtime, edge functions, analytics and Studio are left out. The versions in `compose.yml` are those of Supabase's self-hosted release 0.8.7, pinned by digest.

## Set up

You need Linux with Docker and its Compose plugin, `gpg`, systemd, and Node 22 or later for the tests.

```sh
server/lectern-server init      # new secrets in ~/srv/lectern-accounts/secrets.env
server/lectern-server install   # copies the server to ~/srv/lectern-accounts/app, and turns on the daily backup
~/srv/lectern-accounts/app/lectern-server start
```

From then on, use the copy in `~/srv/lectern-accounts/app`. It doesn't depend on a branch being checked out. For the daily job to run while nobody is logged in, `loginctl show-user "$USER" -p Linger` has to say `yes`.

**Copy `BACKUP_KEY` from the secrets file into a password manager.** Without it no backup can be read, and it is on the same disk as the data.

| Address | What it is |
|---|---|
| `127.0.0.1:8471` | The server, for this computer |
| `127.0.0.1:8472` | The server, for Tailscale Serve |
| `127.0.0.1:8473` | The caught emails, with the codes. Only on this computer. |

### On a private network

```sh
tailscale serve --bg --https=8471 http://127.0.0.1:8472
```

This makes it reachable as `https://<computer>.<tailnet>.ts.net:8471`, for people in the tailnet whose login is in `TAILNET_LOGINS` in the secrets file (with commas between them). Everyone else in the tailnet, and devices that belong to a tag, get 403. Run `start` after changing the list. `tailscale serve --https=8471 off` takes it back. Never use `tailscale funnel` for it: that is the internet.

To read a code on another computer: `ssh -L 8473:127.0.0.1:8473 <computer>`, then open `http://localhost:8473`.

## Day to day

```sh
lectern-server status          # what runs, how much is stored, which backups there are
lectern-server logs [service]
lectern-server stop
lectern-server start           # also after a change of settings
lectern-server restart
lectern-server sql             # a database prompt; add -c "select …" for one query
```

After a reboot Docker starts everything again, unless you had stopped it.

**Settings.** The limits of the gateway and of sign-in are in `config/limits.env`. The limits on what a person may store and how often they may call are rows in the database, and count at once:

```sh
lectern-server sql -c "update lectern.setting set value = 2147483648 where name = 'bytes_per_person'"
```

**Update.** Change the image tags and digests in `compose.yml` together, to those of one [self-hosted release](https://github.com/supabase/supabase/blob/master/docker/CHANGELOG.md), and read its notes. Then run `server/lectern-server test`, `lectern-server backup`, `server/lectern-server install` and `lectern-server start`. A new major version of Postgres needs Supabase's own upgrade steps.

**A change to the tables** is a new file in `migrations/`, named like the first one. `start` runs those that haven't run yet. The names and the table that remembers them are those of the Supabase CLI, so that a hosted Supabase takes the same files.

## Backups

A timer runs `lectern-server daily` at 04:50, or after the next start if the computer was off. It

1. removes the backups that are about 7 days old, also when a new one can't be made,
2. removes addresses that asked for a code over a day ago and never used it,
3. makes a new backup in `~/backups/lectern-accounts`, encrypted with `BACKUP_KEY` (GnuPG, AES-256), and reads it back.

A deleted account is therefore gone from the backups 7 days later, if the computer runs. **A second copy, wherever it goes, has to keep the same 7 days.**

```sh
lectern-server backup
lectern-server restore-test [file]   # loads a backup, or the newest, into a throwaway database and checks it
lectern-server restore file          # replaces the real data; asks first, and makes a backup before
```

After `restore`, everyone has a new epoch with the same `key_check`, and has to sign in again. A record has the `rev` it had in the backup, which can be lower than a Mac remembers. The new epoch is needed: the counters went back, and a Mac that keeps its old position would miss what is written next. Someone who deleted their account after that backup was made is back too, so delete them again: `delete from auth.users where email = '…'`.

To restore on a new computer, put the old `BACKUP_KEY` into the new secrets file first.

## Test

```sh
server/lectern-server test            # everything, in about a minute
server/lectern-server test records    # one suite: records, signin, recovery or backup
```

Each suite makes a server of its own, with new secrets, free ports and made-up people, and removes it afterwards. None can reach the real one.

## The protocol, version 1

Every request needs the header `apikey` with `PUBLISHABLE_KEY` from the secrets file. It is not a secret: it is in the app. A person is known by `Authorization: Bearer <access token>`. Requests and answers are JSON, and `Content-Length` is needed.

### Signing in

| Request | Body | Answer |
|---|---|---|
| `POST /auth/v1/otp` | `{email}` | `{}`, the same whether or not the address has an account, after about a second |
| `POST /auth/v1/verify` | `{email, token}`; `token` is the code | `{access_token, refresh_token, expires_in, user: {id, email, …}, …}`, or 403 `wrong_code` |
| `POST /auth/v1/token?grant_type=refresh_token` | `{refresh_token}` | The same as `verify`, with a new `refresh_token`; the old one is used up. Or 401 `signed_out` |
| `POST /auth/v1/logout?scope=local` | `{}` | `{}`. `global` ends the sessions of all Macs, `others` those of the other ones. |

A code is valid for 10 minutes and works once. An access token is valid for an hour, but stops working at once when its session ends. The first `verify` of an address makes the person; `start_account` then makes the account.

### Records

`POST /rest/v1/rpc/<function>`, with the arguments as a JSON object. Bytes are base64 with padding and without line breaks.

| Function | Arguments | Answer |
|---|---|---|
| `hello` | | `{protocol: 1, epoch, key_check, last_seq, bytes_used, bytes_allowed}`. `epoch` and `key_check` are null before `start_account`. |
| `start_account` | `key_check` (up to 1024 bytes) | `{status: "started", epoch}`, or `{status: "exists"}`, which changed nothing |
| `put` | `epoch, id, base_rev, write_id, deleted, body` | `{status: "saved", rev, seq}`, `{status: "conflict", rev, seq}`, or `{status: …}` with `too_big`, `full` or `wrong_epoch` |
| `changes` | `epoch, after_seq, max_count` (1 to 1000) | `{status: "ok", records: [{id, rev, seq, write_id, deleted, body, updated_at}], more}`, or `{status: "wrong_epoch"}` |
| `reset_account` | `epoch, new_key_check` | `{status: "reset", epoch}`, or `{status: "wrong_epoch"}` |
| `delete_account` | | `{status: "deleted"}` |

- `id` is 64 lowercase hex characters. `base_rev` is the version a change is based on, 0 for a new record.
- For a deletion `deleted` is true and `body` is null or left out. The row stays, so that other Macs learn of it.
- A `put` with the `write_id` of the current version gets the same `saved` again, so a call whose answer was lost can be repeated.
- A `conflict` with `rev` 0 and `seq` 0 means that there is no such record.
- Before `start_account`, `put`, `changes` and `reset_account` answer `wrong_epoch`.
- After a reset, `seq` starts at 1 again.
- `changes` stops at `max_count` or about 8 MiB of bodies, but has at least one record if there is one.
- A person's calls run one after the other. Sending several at once is safe, and doesn't make them faster.

### Errors

An error is `{code, message}` with an HTTP status. Go by the status; `code` says more where it is listed.

| Status | `code` | What to do |
|---|---|---|
| 400 | `malformed`, or a code of Postgres or PostgREST | A mistake in the program. Don't repeat it. |
| 401 | `signed_out`, or another | Refresh the token once. If that gives 401 too, sign in again. |
| 401 | `wrong_apikey` | The app has the wrong key. |
| 403 | `wrong_code` | The code is wrong, used or expired. |
| 403 | `not_allowed` | This login may not use the private server. |
| 429 | `too_many_requests`, `too_many_calls` | Wait as many seconds as the header `Retry-After` says. |
| 503 | `unavailable` | Try again later, with the same `write_id`. |

## How it keeps people apart

- Every function takes the person from the token, and checks that the session still exists.
- The tables are in the schema `lectern`, which PostgREST doesn't serve. `anon` and `authenticated` have no right to it, and row-level security without any policy is a second barrier.
- The functions run with raised rights and an empty `search_path`. `anon` can't run them.
- The gateway passes on only the requests above, and always tells Auth to create the person. Otherwise Auth's answer would tell whether an address has an account.
- `db`, `auth` and `rest` are in a network without a way out and publish no ports.
- No log has an address, a code, a token or a body in it.

## Before it is opened to the internet

- Send real email, and take Mailpit out.
- The limits per address are in the gateway's memory, so a restart forgets them. On a hosted Supabase there is no such gateway, and the limits on wrong codes, the check of `create_user` and the answer after a second need another place.
- Someone who knows an address can use up its wrong codes, and so keep that person from signing in on another Mac for a while. Macs that are signed in are not affected.
- Deletions and tiny records count for almost nothing in `bytes_used`, so the number of rows per person has no limit of its own.
