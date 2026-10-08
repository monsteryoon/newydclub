-- =====================================================================
-- 뉴영덕연합회 홈페이지 관리자 기능 설정 (한 번만 실행)
-- Supabase 대시보드 > SQL Editor > New query 에 전체를 붙여넣고 Run 을 누르세요.
-- 여러 번 실행해도 안전합니다 (이미 있는 것은 건너뜁니다).
-- =====================================================================

-- 1) 관리자 목록 ------------------------------------------------------------
create table if not exists public.site_admins (
  email text primary key
);
-- 현재 Supabase에 등록된 로그인 계정(공지사항 관리자)을 관리자로 등록
insert into public.site_admins(email)
  select lower(email) from auth.users where email is not null
  on conflict do nothing;

create or replace function public.is_site_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.site_admins
    where email = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;

-- 2) 메인 화면 문구·사진 -----------------------------------------------------
create table if not exists public.site_settings (
  key text primary key,
  value text,
  updated_at timestamptz not null default now()
);

-- 3) 행사 사진첩 -------------------------------------------------------------
create table if not exists public.albums (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  event_date date,
  description text,
  cover_url text,
  created_at timestamptz not null default now()
);
create table if not exists public.album_photos (
  id uuid primary key default gen_random_uuid(),
  album_id uuid not null references public.albums(id) on delete cascade,
  url text not null,
  caption text,
  sort integer not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists album_photos_album_idx on public.album_photos(album_id, sort);

-- 4) 게시판 (활동소식·언론보도·자료실 등) --------------------------------------
create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  board text not null,
  title text not null,
  body text,
  images jsonb not null default '[]'::jsonb,
  link_url text,
  file_url text,
  file_name text,
  pinned boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists posts_board_idx on public.posts(board, created_at desc);

-- 5) 조직도 ------------------------------------------------------------------
create table if not exists public.org_units (
  id uuid primary key default gen_random_uuid(),
  section text not null,          -- leader(회장단) / branch(지회) / committee(위원회)
  tier integer not null default 0, -- 회장단 줄 번호 (같은 번호는 한 줄에 표시)
  title text not null,             -- 직책 또는 지회·위원회 이름
  leader text,                     -- 지회장·위원장 이름
  members text,                    -- 회원 이름 (쉼표로 구분)
  featured boolean not null default false,
  wide boolean not null default false,
  sort integer not null default 0
);

-- 6) 회원 명단 (회원검색) ------------------------------------------------------
create table if not exists public.members (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  role text,
  "group" text,
  business text,
  sort integer not null default 0
);

-- 7) 보안 규칙: 누구나 보기 가능, 관리자만 수정 ------------------------------------
do $$
declare t text;
begin
  foreach t in array array['site_settings','albums','album_photos','posts','org_units','members'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "public read" on public.%I', t);
    execute format('create policy "public read" on public.%I for select using (true)', t);
    execute format('drop policy if exists "admin write" on public.%I', t);
    execute format('create policy "admin write" on public.%I for all to authenticated using (public.is_site_admin()) with check (public.is_site_admin())', t);
  end loop;
end $$;
alter table public.site_admins enable row level security;

-- 8) 사진 저장소 --------------------------------------------------------------
insert into storage.buckets (id, name, public)
  values ('site-media', 'site-media', true)
  on conflict (id) do update set public = true;

drop policy if exists "site-media public read" on storage.objects;
create policy "site-media public read" on storage.objects
  for select using (bucket_id = 'site-media');
drop policy if exists "site-media admin insert" on storage.objects;
create policy "site-media admin insert" on storage.objects
  for insert to authenticated with check (bucket_id = 'site-media' and public.is_site_admin());
drop policy if exists "site-media admin update" on storage.objects;
create policy "site-media admin update" on storage.objects
  for update to authenticated using (bucket_id = 'site-media' and public.is_site_admin());
drop policy if exists "site-media admin delete" on storage.objects;
create policy "site-media admin delete" on storage.objects
  for delete to authenticated using (bucket_id = 'site-media' and public.is_site_admin());

-- 8-1) 회원카드: 사진·지역, 공개 전화번호
-- 1) 회원 사진·지역 칸 추가 (누구나 볼 수 있는 정보)
alter table public.members add column if not exists photo_url text;
alter table public.members add column if not exists region text;

-- 2) 전화번호는 별도 보관: "공개"로 체크한 번호만 홈페이지에서 읽을 수 있음
create table if not exists public.member_contacts (
  member_id uuid primary key references public.members(id) on delete cascade,
  phone text,
  phone_public boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.member_contacts enable row level security;
drop policy if exists "public read shared phones" on public.member_contacts;
create policy "public read shared phones" on public.member_contacts
  for select using (phone_public = true);
drop policy if exists "admin all" on public.member_contacts;
create policy "admin all" on public.member_contacts
  for all to authenticated using (public.is_site_admin()) with check (public.is_site_admin());


-- 9) 회원 이름 보호: 이름·정보 공개 동의 칸, 원본 명단·조직도는 관리자만 읽기
alter table public.members add column if not exists name_public boolean not null default false;
drop policy if exists "public read" on public.members;
drop policy if exists "public read" on public.org_units;
-- (조직도·회원 명단은 관리자 화면에서 입력합니다. 실명은 이 파일에 넣지 않습니다.)

-- 완료! 'Success. No rows returned' 가 보이면 정상입니다.
