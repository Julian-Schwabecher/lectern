-- Lectern accounts, protocol version 1. The README describes the protocol.
-- The server stores encrypted bytes and never has a key.
--
-- The tables are in a schema that the REST gateway doesn't serve and that the API roles
-- can't use. The six functions in public are the only way in.

create schema lectern;
revoke all on schema lectern from public;

-- Settings, so that a limit can change without a migration.
create table lectern.setting (
  name  text primary key,
  value bigint not null check (value >= 0)
);
insert into lectern.setting (name, value) values
  ('bytes_per_person', 1073741824),   -- 1 GiB
  ('bytes_per_record', 8388608),      -- 8 MiB
  ('bytes_per_answer', 8388608),      -- where changes() stops
  ('records_per_answer', 1000),       -- the most max_count can ask for
  ('bytes_per_key_check', 1024),
  ('calls_per_minute', 1200);         -- per person, all functions together

create table lectern.account (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  epoch      uuid not null default gen_random_uuid(),
  key_check  bytea not null,
  last_seq   bigint not null default 0,
  bytes_used bigint not null default 0 check (bytes_used >= 0),
  created_at timestamptz not null default now()
);

create table lectern.record (
  user_id    uuid not null references lectern.account (user_id) on delete cascade,
  id         text not null check (id ~ '^[0-9a-f]{64}$'),
  rev        bigint not null check (rev >= 1),
  seq        bigint not null check (seq >= 1),
  write_id   uuid not null,
  deleted    boolean not null,
  body       bytea,
  updated_at timestamptz not null default now(),
  primary key (user_id, id),
  unique (user_id, seq),
  check (deleted = (body is null))
);
-- Encrypted bytes don't compress, so don't try.
alter table lectern.record alter column body set storage external;

-- Counts calls. Not worth keeping after a crash, so it is unlogged.
create unlogged table lectern.calls (
  user_id uuid primary key references auth.users (id) on delete cascade,
  minute  timestamptz not null,
  count   integer not null
);

-- The second barrier: no policy, so nobody but the owner sees a row.
alter table lectern.setting enable row level security;
alter table lectern.account enable row level security;
alter table lectern.record  enable row level security;
alter table lectern.calls   enable row level security;
revoke all on all tables in schema lectern from public, anon, authenticated, service_role;


create function lectern.setting_value(setting_name text) returns bigint
language sql stable set search_path = ''
as $$ select s.value from lectern.setting s where s.name = setting_name $$;

-- Ends the call with an HTTP status and a code that a program can read.
create function lectern.fail(status integer, code text, message text, headers json default '{}')
returns void language plpgsql set search_path = ''
as $$
begin
  raise sqlstate 'PGRST' using
    message = json_build_object('code', code, 'message', message)::text,
    detail  = json_build_object('status', status, 'headers', headers)::text;
end $$;

-- Every function starts here. Returns the person of the token, if their session still exists:
-- a token outlives a sign-out or a deleted account by up to an hour, and this closes that gap.
-- The row it updates stays locked until the call ends, so one person's calls run one at a time
-- and always take their locks in the same order.
create function lectern.enter() returns uuid
language plpgsql set search_path = ''
as $$
declare
  person  uuid := auth.uid();
  session uuid := (auth.jwt() ->> 'session_id')::uuid;
  this_minute timestamptz := date_trunc('minute', clock_timestamp());
  calls_made  integer;
begin
  if person is null or session is null then
    perform lectern.fail(401, 'signed_out', 'Sign in first.');
  end if;
  begin
    insert into lectern.calls as c (user_id, minute, count) values (person, this_minute, 1)
    on conflict (user_id) do update
      set count  = case when c.minute = excluded.minute then c.count + 1 else 1 end,
          minute = excluded.minute
    returning c.count into calls_made;
  exception when foreign_key_violation then
    perform lectern.fail(401, 'signed_out', 'This account no longer exists.');
  end;
  if not exists (select from auth.sessions s where s.id = session and s.user_id = person) then
    perform lectern.fail(401, 'signed_out', 'This session has ended. Sign in again.');
  end if;
  if calls_made > lectern.setting_value('calls_per_minute') then
    perform lectern.fail(429, 'too_many_calls', 'Too many calls. Try again in a minute.',
                         '{"Retry-After": "60"}');
  end if;
  return person;
end $$;

create function lectern.from_base64(value text, field text) returns bytea
language plpgsql immutable set search_path = ''
as $$
declare bytes bytea;
begin
  begin
    bytes := decode(value, 'base64');
  exception when invalid_parameter_value then
    bytes := null;
  end;
  -- decode() also takes line breaks, and an = in the middle.
  if value is not null and (bytes is null
     or length(value) <> (octet_length(bytes) + 2) / 3 * 4
     or strpos(rtrim(value, '='), '=') > 0) then
    perform lectern.fail(400, 'malformed', field || ' is not base64.');
  end if;
  return bytes;
end $$;

-- encode() breaks lines; the protocol has none.
create function lectern.to_base64(value bytea) returns text
language sql immutable set search_path = ''
as $$ select replace(encode(value, 'base64'), E'\n', '') $$;

create function lectern.read_key_check(value text) returns bytea
language plpgsql set search_path = ''
as $$
declare bytes bytea := lectern.from_base64(value, 'key_check');
begin
  if bytes is null or octet_length(bytes) not between 1 and lectern.setting_value('bytes_per_key_check') then
    perform lectern.fail(400, 'malformed', 'key_check is missing or has the wrong size.');
  end if;
  return bytes;
end $$;


create function public.hello() returns json
language plpgsql security definer set search_path = ''
as $$
declare
  person uuid := lectern.enter();
  mine   lectern.account;
begin
  select * into mine from lectern.account a where a.user_id = person;
  return json_build_object(
    'protocol', 1,
    'epoch', mine.epoch,
    'key_check', lectern.to_base64(mine.key_check),
    'last_seq', coalesce(mine.last_seq, 0),
    'bytes_used', coalesce(mine.bytes_used, 0),
    'bytes_allowed', lectern.setting_value('bytes_per_person'));
end $$;


create function public.start_account(key_check text) returns json
language plpgsql security definer set search_path = ''
as $$
declare
  person    uuid := lectern.enter();
  new_epoch uuid;
begin
  insert into lectern.account (user_id, key_check)
  values (person, lectern.read_key_check(start_account.key_check))
  on conflict (user_id) do nothing
  returning epoch into new_epoch;
  if new_epoch is null then
    return json_build_object('status', 'exists');
  end if;
  return json_build_object('status', 'started', 'epoch', new_epoch);
end $$;


create function public.put(
  epoch uuid, id text, base_rev bigint, write_id uuid, deleted boolean, body text default null
) returns json
language plpgsql security definer set search_path = ''
as $$
declare
  person   uuid := lectern.enter();
  mine     lectern.account;
  current_rev      bigint;
  current_seq      bigint;
  current_write_id uuid;
  current_size     bigint;
  bytes    bytea;
  size     bigint;
  most     bigint := lectern.setting_value('bytes_per_record');
begin
  if put.id is null or put.id !~ '^[0-9a-f]{64}$' then
    perform lectern.fail(400, 'malformed', 'id must be 64 lowercase hex characters.');
  end if;
  if put.base_rev is null or put.base_rev < 0 then
    perform lectern.fail(400, 'malformed', 'base_rev must be 0 or more.');
  end if;
  if put.write_id is null then
    perform lectern.fail(400, 'malformed', 'write_id is missing.');
  end if;
  if put.deleted is null or put.deleted <> (put.body is null) then
    perform lectern.fail(400, 'malformed', 'A record needs a body, and a deletion must have none.');
  end if;
  bytes := lectern.from_base64(put.body, 'body');
  size  := coalesce(octet_length(bytes), 0);
  if not put.deleted and size = 0 then
    perform lectern.fail(400, 'malformed', 'body is empty.');
  end if;

  -- The lock comes before the next seq is taken, and lasts until the commit. So a lower seq
  -- can't be committed after a higher one.
  select * into mine from lectern.account a where a.user_id = person for update;
  if mine.epoch is distinct from put.epoch or mine.epoch is null then
    return json_build_object('status', 'wrong_epoch');
  end if;

  select r.rev, r.seq, r.write_id, coalesce(octet_length(r.body), 0)
    into current_rev, current_seq, current_write_id, current_size
    from lectern.record r where r.user_id = person and r.id = put.id;
  current_rev  := coalesce(current_rev, 0);
  current_seq  := coalesce(current_seq, 0);
  current_size := coalesce(current_size, 0);

  if current_write_id = put.write_id then
    return json_build_object('status', 'saved', 'rev', current_rev, 'seq', current_seq);
  end if;
  if put.base_rev <> current_rev then
    return json_build_object('status', 'conflict', 'rev', current_rev, 'seq', current_seq);
  end if;
  if size > most then
    return json_build_object('status', 'too_big');
  end if;
  -- Someone who is over the limit can still delete, or make a record smaller.
  if size > current_size
     and mine.bytes_used - current_size + size > lectern.setting_value('bytes_per_person') then
    return json_build_object('status', 'full');
  end if;

  update lectern.account a
     set last_seq = a.last_seq + 1, bytes_used = a.bytes_used - current_size + size
   where a.user_id = person
   returning a.last_seq into current_seq;
  current_rev := current_rev + 1;
  insert into lectern.record as r (user_id, id, rev, seq, write_id, deleted, body)
  values (person, put.id, current_rev, current_seq, put.write_id, put.deleted, bytes)
  on conflict on constraint record_pkey do update
    set rev = excluded.rev, seq = excluded.seq, write_id = excluded.write_id,
        deleted = excluded.deleted, body = excluded.body, updated_at = now();
  return json_build_object('status', 'saved', 'rev', current_rev, 'seq', current_seq);
end $$;


create function public.changes(epoch uuid, after_seq bigint, max_count integer) returns json
language plpgsql security definer set search_path = ''
as $$
declare
  person uuid := lectern.enter();
  mine   lectern.account;
  most   integer := lectern.setting_value('records_per_answer');
  answer json;
begin
  if changes.after_seq is null or changes.after_seq < 0 then
    perform lectern.fail(400, 'malformed', 'after_seq must be 0 or more.');
  end if;
  if changes.max_count is null or changes.max_count not between 1 and most then
    perform lectern.fail(400, 'malformed', 'max_count must be from 1 to ' || most || '.');
  end if;

  -- The share lock keeps a reset from landing between the check and the read.
  select * into mine from lectern.account a where a.user_id = person for share;
  if mine.epoch is distinct from changes.epoch or mine.epoch is null then
    return json_build_object('status', 'wrong_epoch');
  end if;

  with candidate as (          -- one more than asked for, to know whether there is more
    select r.id, r.seq, octet_length(r.body) as size
      from lectern.record r
     where r.user_id = person and r.seq > changes.after_seq
     order by r.seq
     limit changes.max_count + 1
  ), counted as (
    select c.id, c.seq,
           row_number() over (order by c.seq) as place,
           sum(coalesce(c.size, 0)) over (order by c.seq) as total
      from candidate c
  ), chosen as (
    select c.id, c.seq from counted c
     where c.place = 1
        or (c.place <= changes.max_count and c.total <= lectern.setting_value('bytes_per_answer'))
  )
  select json_build_object(
    'status', 'ok',
    'records', coalesce((
      select json_agg(json_build_object(
               'id', r.id, 'rev', r.rev, 'seq', r.seq, 'write_id', r.write_id,
               'deleted', r.deleted, 'body', lectern.to_base64(r.body),
               'updated_at', r.updated_at) order by r.seq)
        from chosen c join lectern.record r on r.user_id = person and r.id = c.id), '[]'::json),
    'more', (select count(*) from candidate) > (select count(*) from chosen))
  into answer;
  return answer;
end $$;


create function public.reset_account(epoch uuid, new_key_check text) returns json
language plpgsql security definer set search_path = ''
as $$
declare
  person    uuid := lectern.enter();
  bytes     bytea := lectern.read_key_check(reset_account.new_key_check);
  old_epoch uuid;
  new_epoch uuid := gen_random_uuid();
begin
  select a.epoch into old_epoch from lectern.account a where a.user_id = person for update;
  if old_epoch is distinct from reset_account.epoch or old_epoch is null then
    return json_build_object('status', 'wrong_epoch');
  end if;
  delete from lectern.record r where r.user_id = person;
  update lectern.account a
     set epoch = new_epoch, key_check = bytes, last_seq = 0, bytes_used = 0
   where a.user_id = person;
  return json_build_object('status', 'reset', 'epoch', new_epoch);
end $$;


create function public.delete_account() returns json
language plpgsql security definer set search_path = ''
as $$
declare person uuid := lectern.enter();
begin
  -- These two have no foreign key to the person. This server writes neither, a hosted one may.
  delete from auth.audit_log_entries e where e.payload ->> 'actor_id' = person::text;
  delete from auth.flow_state f where f.user_id = person;
  -- Everything else goes with the person: sessions, codes, the account and its records.
  delete from auth.users u where u.id = person;
  return json_build_object('status', 'deleted');
end $$;


revoke all on all functions in schema lectern from public, anon, authenticated, service_role;
revoke all on function
  public.hello(), public.start_account(text), public.put(uuid, text, bigint, uuid, boolean, text),
  public.changes(uuid, bigint, integer), public.reset_account(uuid, text), public.delete_account()
from public, anon, authenticated, service_role;
grant execute on function
  public.hello(), public.start_account(text), public.put(uuid, text, bigint, uuid, boolean, text),
  public.changes(uuid, bigint, integer), public.reset_account(uuid, text), public.delete_account()
to authenticated;

-- Supabase's 8 seconds are short for deleting a full account.
alter role authenticated set statement_timeout = '30s';

notify pgrst, 'reload schema';
notify pgrst, 'reload config';
