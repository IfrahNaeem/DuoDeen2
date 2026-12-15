-- =====================================================================
-- DuoDeen V4 — run ONCE in Supabase → SQL Editor → New query → Run.
-- (Run duodeen_v3.sql first if you have not already.)
-- Adds:
--   1. Mutual goal editing: partners can add / edit / delete each
--      other's goals for today (safe server function).
--   2. Task-complete notifications to the partner + Department Head.
-- Does NOT delete or change any existing data. Safe to run more than once.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Edit my partner's goals (only same pair, only today / yesterday)
-- ---------------------------------------------------------------------
create or replace function public.duodeen_set_partner_goals(target uuid, day date, new_goals jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare
  me_id      uuid := auth.uid();
  my_pair    uuid;
  their_pair uuid;
  r          public.daily_entries;
begin
  if me_id is null then raise exception 'Please log in again.'; end if;
  if new_goals is null or jsonb_typeof(new_goals) <> 'array' then raise exception 'Invalid goals.'; end if;
  if jsonb_array_length(new_goals) > 5 then raise exception 'Max 5 goals.'; end if;
  if day is null or abs(day - current_date) > 1 then raise exception 'You can only edit today''s goals.'; end if;

  select pair_id into my_pair    from public.profiles where id = me_id;
  select pair_id into their_pair from public.profiles where id = target;
  if my_pair is null or target = me_id or their_pair is distinct from my_pair then
    raise exception 'You can only edit your partner''s goals.';
  end if;

  insert into public.daily_entries (user_id, pair_id, date, goals)
  values (target, my_pair, day, new_goals)
  on conflict (user_id, date) do update
    set goals = excluded.goals, pair_id = excluded.pair_id
  returning * into r;            -- score is recalculated by the score trigger

  return row_to_json(r);
end $$;

grant execute on function public.duodeen_set_partner_goals(uuid, date, jsonb) to authenticated;

-- ---------------------------------------------------------------------
-- 2. Department Head
--    Make someone Department Head (they must have a DuoDeen account):
--      update public.profiles set is_dept_head = true where email = 'head@example.com';
-- ---------------------------------------------------------------------
alter table public.profiles add column if not exists is_dept_head boolean not null default false;

-- Users cannot make themselves Department Head from the app
-- (only you, from the SQL Editor).
create or replace function public.duodeen_dept_head_guard()
returns trigger language plpgsql as $$
begin
  if auth.uid() is not null and new.is_dept_head is distinct from old.is_dept_head then
    new.is_dept_head := old.is_dept_head;
  end if;
  return new;
end $$;

drop trigger if exists duodeen_dept_head_guard on public.profiles;
create trigger duodeen_dept_head_guard
  before update on public.profiles
  for each row execute function public.duodeen_dept_head_guard();

-- ---------------------------------------------------------------------
-- 3. Notifications inbox (each phone listens to its own rows live)
-- ---------------------------------------------------------------------
create table if not exists public.duo_notifications (
  id            uuid primary key default gen_random_uuid(),
  recipient_id  uuid not null references auth.users(id) on delete cascade,
  sender_id     uuid references auth.users(id) on delete set null,
  title         text not null,
  body          text not null default '',
  is_read       boolean not null default false,
  created_at    timestamptz not null default now()
);
create index if not exists duo_notifications_recipient_idx
  on public.duo_notifications (recipient_id, created_at desc);

alter table public.duo_notifications enable row level security;

drop policy if exists "notifications: read mine" on public.duo_notifications;
create policy "notifications: read mine" on public.duo_notifications
  for select to authenticated using (recipient_id = auth.uid());

drop policy if exists "notifications: mark mine read" on public.duo_notifications;
create policy "notifications: mark mine read" on public.duo_notifications
  for update to authenticated
  using (recipient_id = auth.uid()) with check (recipient_id = auth.uid());

grant select, update on public.duo_notifications to authenticated;

-- Called by the app when I tick a goal as done.
-- Sends "<name> completed a task" + today's score to my partner and every Department Head.
create or replace function public.duodeen_notify_task_done(goal_title text, day date)
returns int language plpgsql security definer set search_path = public as $$
declare
  me     public.profiles;
  pts    int;
  who    text;
  n      int;
begin
  if auth.uid() is null then return 0; end if;
  select * into me from public.profiles where id = auth.uid();
  if me.id is null then return 0; end if;

  select score into pts from public.daily_entries
   where user_id = me.id and date = coalesce(day, current_date);
  who := coalesce(nullif(trim(me.name), ''), 'Your partner');

  insert into public.duo_notifications (recipient_id, sender_id, title, body)
  select p.id,
         me.id,
         who || ' completed a task ✅',
         '"' || left(coalesce(goal_title, 'Goal'), 80) || '" done · Today''s score: '
           || coalesce(pts, 0) || '/120'
    from public.profiles p
   where p.id <> me.id
     and ((me.pair_id is not null and p.pair_id = me.pair_id) or p.is_dept_head);

  get diagnostics n = row_count;
  return n;
end $$;

grant execute on function public.duodeen_notify_task_done(text, date) to authenticated;

-- ---------------------------------------------------------------------
-- 4. Realtime for the inbox
-- ---------------------------------------------------------------------
do $$
begin
  begin
    alter publication supabase_realtime add table public.duo_notifications;
  exception when duplicate_object then null;
  end;
end $$;

-- Done ✅
