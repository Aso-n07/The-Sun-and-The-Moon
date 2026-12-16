-- =====================================================================
-- 해님 달님 공포 게임 DB 스키마 (Supabase / PostgreSQL)
-- 실행 순서: 이 파일 전체를 Supabase SQL Editor에 붙여넣고 Run
-- =====================================================================

-- ---------- 1. 마스터 데이터 (게임 안의 고정 목록) ----------
create table if not exists public.items (
  code        text primary key,
  name        text not null,
  description text,
  image_path  text,
  sort_order  int  not null default 0
);

create table if not exists public.endings (
  code              text primary key,
  name              text not null,
  description       text,
  reward_item_code  text references public.items(code),
  sort_order        int  not null default 0
);

create table if not exists public.ghosts (
  code        text primary key,
  name        text not null,
  description text,
  image_path  text,
  sort_order  int  not null default 0
);

-- ---------- 2. 사용자 프로필 (Supabase Auth 사용자와 1:1) ----------
create table if not exists public.profiles (
  id                 uuid primary key references auth.users(id) on delete cascade,
  username           text unique not null,
  nickname           text,
  play_seconds       int  not null default 180 check (play_seconds in (180, 360)),
  hidden_branch_on   boolean not null default false,
  created_at         timestamptz not null default now()
);

-- ---------- 3. 사용자 기록 ----------
create table if not exists public.user_items (
  user_id      uuid references public.profiles(id) on delete cascade,
  item_code    text references public.items(code),
  acquired_at  timestamptz not null default now(),
  primary key (user_id, item_code)
);

create table if not exists public.user_endings (
  user_id      uuid references public.profiles(id) on delete cascade,
  ending_code  text references public.endings(code),
  first_at     timestamptz not null default now(),
  play_count   int not null default 1,
  primary key (user_id, ending_code)
);

create table if not exists public.user_ghosts (
  user_id     uuid references public.profiles(id) on delete cascade,
  ghost_code  text references public.ghosts(code),
  seen_at     timestamptz not null default now(),
  primary key (user_id, ghost_code)
);

-- ---------- 4. 마스터 데이터 초기값 (스토리 문서 기준) ----------
insert into public.items (code, name, description, sort_order) values
  ('yak',     '잘 마른 약쑥 뭉치',              '창귀의 문 앞에서 얻은 약쑥.', 1),
  ('ember',   '아궁이의 잉걸불',               '어둑시니를 이겨낸 뒤 남은 불씨.', 2),
  ('hanji',   '동물 기름이 묻은 한지 뭉치',    '여우누이 사건 후 남은 한지.', 3),
  ('bamboo',  '속이 빈 대나무 통',             '아침을 맞이한 대가로 남은 통.', 4),
  ('hwaseop', '화섭자',                        '네 재료를 합쳐 만든 불씨.', 5)
on conflict (code) do nothing;

insert into public.endings (code, name, description, reward_item_code, sort_order) values
  ('bad1',    '배드엔딩 1 - 창귀',           '문을 열어 창귀에게 잡혔다.',       'yak',  1),
  ('bad2',    '배드엔딩 2 - 어둑시니',       '눈을 감지 못해 어둑시니에게 잡혔다.', 'ember', 2),
  ('bad3',    '배드엔딩 3 - 여우누이',       '여우누이에게 당했다.',             'hanji', 3),
  ('normal4', '노멀엔딩 - 어머니를 다시 볼 수 없었다', '아침까지 살아남았지만 어머니는 돌아오지 않았다.', 'bamboo', 4),
  ('bad5',    '배드엔딩 5 - 장산범',         '문을 열어 장산범에게 잡혔다.',     null,   5),
  ('hidden6', '히든엔딩 - 전원 생존',        '어머니가 돌아왔다.',               null,   6)
on conflict (code) do nothing;

insert into public.ghosts (code, name, description, sort_order) values
  ('changgui',    '창귀',     '호랑이에게 잡아먹힌 어머니. 목소리로 문을 열게 한다.', 1),
  ('eojuksini',   '어둑시니', '시선을 주면 커지는 귀신. 눈을 감겨야 한다.',          2),
  ('yeou_nui',    '여우누이', '누이의 이불 속에 숨은 여우 귀신.',                    3),
  ('jangsanbeom', '장산범',   '어머니가 살아 있는 분기에서 창귀 대신 나타난다.',      4)
on conflict (code) do nothing;

-- ---------- 5. 신규 가입 시 프로필 자동 생성 ----------
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, username, nickname)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'username', new.email),
    coalesce(new.raw_user_meta_data->>'nickname', '플레이어')
  );
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- 6. 게임 기록 함수 (보안상 클라이언트가 직접 INSERT하지 않고 함수로 기록) ----------

-- 엔딩 달성: 엔딩 기록 + 횟수 증가, 보상 아이템은 처음 한 번만 지급
create or replace function public.record_ending(p_ending text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_reward text;
begin
  insert into public.user_endings (user_id, ending_code)
  values (auth.uid(), p_ending)
  on conflict (user_id, ending_code)
  do update set play_count = public.user_endings.play_count + 1;

  select reward_item_code into v_reward from public.endings where code = p_ending;
  if v_reward is not null then
    insert into public.user_items (user_id, item_code)
    values (auth.uid(), v_reward)
    on conflict (user_id, item_code) do nothing;
  end if;
end;
$$;

-- 귀신 목격 기록 (처음 한 번만 저장)
create or replace function public.record_ghost(p_ghost text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.user_ghosts (user_id, ghost_code)
  values (auth.uid(), p_ghost)
  on conflict (user_id, ghost_code) do nothing;
end;
$$;

-- 화섭자 조합: 재료 4개가 모두 있고 화섭자가 없을 때만 만들어짐
create or replace function public.craft_hwaseop()
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if (select count(*) from public.user_items
        where user_id = auth.uid()
          and item_code in ('yak', 'ember', 'hanji', 'bamboo')) = 4
     and not exists (select 1 from public.user_items
        where user_id = auth.uid() and item_code = 'hwaseop') then
    insert into public.user_items (user_id, item_code) values (auth.uid(), 'hwaseop');
    return true;
  end if;
  return false;
end;
$$;

-- 함수 실행 권한: 로그인한 사용자만
revoke execute on function public.record_ending(text) from public, anon;
revoke execute on function public.record_ghost(text)  from public, anon;
revoke execute on function public.craft_hwaseop()     from public, anon;
grant  execute on function public.record_ending(text) to authenticated;
grant  execute on function public.record_ghost(text)  to authenticated;
grant  execute on function public.craft_hwaseop()     to authenticated;

-- ---------- 7. 보안 정책 (RLS) ----------
alter table public.items         enable row level security;
alter table public.endings       enable row level security;
alter table public.ghosts        enable row level security;
alter table public.profiles      enable row level security;
alter table public.user_items    enable row level security;
alter table public.user_endings  enable row level security;
alter table public.user_ghosts   enable row level security;

-- 마스터 데이터: 누구나 읽기 가능
create policy "master read items"   on public.items   for select to anon, authenticated using (true);
create policy "master read endings" on public.endings for select to anon, authenticated using (true);
create policy "master read ghosts"  on public.ghosts  for select to anon, authenticated using (true);

-- 프로필: 본인 것만 읽기/수정
create policy "own profile read"   on public.profiles for select to authenticated using (auth.uid() = id);
create policy "own profile update" on public.profiles for update to authenticated
  using (auth.uid() = id) with check (auth.uid() = id);

-- 기록: 본인 것만 읽기 (쓰기는 위의 함수로만)
create policy "own items read"    on public.user_items   for select to authenticated using (auth.uid() = user_id);
create policy "own endings read"  on public.user_endings for select to authenticated using (auth.uid() = user_id);
create policy "own ghosts read"   on public.user_ghosts  for select to authenticated using (auth.uid() = user_id);
