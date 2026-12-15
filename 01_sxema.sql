-- =====================================================================
-- TRIKO MES · baza sxemasi (Supabase / PostgreSQL)
-- Bitta baza, har jadvalda korxona_id va qator darajasidagi himoya (RLS):
-- bir tsex boshqa tsexning birorta qatorini hech qaysi yo'l bilan ko'rmaydi.
-- Qo'llash: Supabase → SQL Editor → shu faylni to'liq qo'yib "Run".
-- =====================================================================

-- ---------- Rollar ---------------------------------------------------
do $$ begin
  create type rol as enum ('egasi','rejachi','master','otk','omborchi','buxgalter','toquvchi');
exception when duplicate_object then null; end $$;

-- ---------- Platforma darajasi ---------------------------------------
create table if not exists korxonalar (
  id            uuid primary key default gen_random_uuid(),
  nomi          text not null check (length(trim(nomi)) between 2 and 120),
  tarif         text not null default 'sinov',          -- sinov | asosiy | ai
  mashina_limit int  not null default 60,
  obuna_holati  text not null default 'sinov',          -- sinov | faol | to'xtatilgan
  vaqt_zonasi   text not null default 'Asia/Tashkent',
  yaratilgan    timestamptz not null default now()
);

-- Foydalanuvchi profili (Supabase auth.users bilan 1:1)
create table if not exists profillar (
  id        uuid primary key references auth.users(id) on delete cascade,
  ism       text not null default '',
  telefon   text unique,                                 -- 998901234567
  yaratilgan timestamptz not null default now()
);

-- Kim qaysi korxonada qaysi rolda (rol a'zolikka biriktiriladi)
create table if not exists azoliklar (
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  rol        rol  not null,
  sex_id     uuid,                                       -- null = butun korxona
  faol       boolean not null default true,
  yaratilgan timestamptz not null default now(),
  primary key (korxona_id, user_id)
);

-- ---------- Korxona tuzilmasi ----------------------------------------
create table if not exists filiallar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  nomi text not null,
  unique (korxona_id, nomi)
);

create table if not exists sexlar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  filial_id  uuid references filiallar(id) on delete set null,
  nomi text not null,
  unique (korxona_id, nomi)
);

create table if not exists mashinalar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  sex_id     uuid references sexlar(id) on delete set null,
  raqam      text not null,                              -- M-01
  marka      text not null default '',
  model      text not null default '',
  diametr    numeric(5,1) check (diametr > 0),           -- dyuym
  gauge      int check (gauge > 0),
  turi       text not null default 'Single jersey',
  sistema    int check (sistema > 0),                    -- feeder soni
  max_rpm    numeric(5,1),
  holat      text not null default 'ishlayapti',         -- ishlayapti | to'xtagan | ta'mirda | bo'sh
  unique (korxona_id, raqam)
);

-- ---------- Ma'lumotnomalar ------------------------------------------
create table if not exists mijozlar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  nomi text not null,
  telefon text,
  unique (korxona_id, nomi)
);

create table if not exists artikullar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  nomi text not null,                                    -- Suprem 30/1
  mato_turi text not null default '',
  gsm numeric(6,1),
  retsept jsonb not null default '{}'::jsonb,            -- ip, nomer, ulush
  unique (korxona_id, nomi)
);

-- ---------- Hujjatlar (hech narsa o'chirilmaydi, bekor qilish = storno) --
create table if not exists hujjat_hisoblagich (
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  turi text not null,
  oxirgi int not null default 0,
  primary key (korxona_id, turi)
);

create table if not exists buyurtmalar (
  id uuid primary key default gen_random_uuid(),
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  raqam      text not null,                              -- B-0001, har korxonada boshidan
  mijoz_id   uuid references mijozlar(id),
  artikul_id uuid references artikullar(id),
  miqdor_kg  numeric(12,2) not null check (miqdor_kg > 0),
  muddat     date,
  ustuvorlik text not null default 'Oddiy',
  ranglar    text not null default '',
  holat      text not null default 'yangi',              -- yangi | jarayonda | yopilgan | storno
  storno_of  uuid references buyurtmalar(id),
  kim        uuid default auth.uid(),
  yaratilgan timestamptz not null default now(),
  unique (korxona_id, raqam)
);

create table if not exists audit (
  id bigserial primary key,
  korxona_id uuid not null references korxonalar(id) on delete cascade,
  vaqt   timestamptz not null default now(),
  kim    uuid default auth.uid(),
  jadval text not null,
  amal   text not null,                                  -- INSERT | UPDATE
  qator_id uuid,
  oldingi jsonb,
  yangi   jsonb
);

create index if not exists azo_user_idx  on azoliklar(user_id);
create index if not exists mash_k_idx    on mashinalar(korxona_id);
create index if not exists buy_k_idx     on buyurtmalar(korxona_id);
create index if not exists audit_k_idx   on audit(korxona_id, vaqt desc);

-- =====================================================================
-- Yordamchi funksiyalar (security definer: RLS ichida aylanib qolmaslik uchun)
-- =====================================================================
create or replace function mening_rolim(k uuid) returns rol
language sql stable security definer set search_path = public as $$
  select rol from azoliklar where korxona_id = k and user_id = auth.uid() and faol
$$;

create or replace function azomi(k uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from azoliklar where korxona_id = k and user_id = auth.uid() and faol)
$$;

create or replace function rol_bormi(k uuid, rollar rol[]) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(mening_rolim(k) = any(rollar), false)
$$;

-- Yangi korxona ochish: ochgan odam avtomatik "egasi" bo'ladi
create or replace function korxona_ochish(p_nomi text) returns uuid
language plpgsql security definer set search_path = public as $$
declare k uuid;
begin
  if auth.uid() is null then raise exception 'Avval tizimga kiring'; end if;
  insert into korxonalar(nomi) values (trim(p_nomi)) returning id into k;
  insert into azoliklar(korxona_id, user_id, rol) values (k, auth.uid(), 'egasi');
  return k;
end $$;

-- Xodim qo'shish (faqat egasi): telefon bo'yicha ro'yxatdan o'tgan odamni topadi
create or replace function xodim_qoshish(k uuid, p_telefon text, p_rol rol) returns void
language plpgsql security definer set search_path = public as $$
declare u uuid;
begin
  if not rol_bormi(k, array['egasi']::rol[]) then raise exception 'Faqat korxona egasi xodim qo''sha oladi'; end if;
  if p_rol = 'egasi' then raise exception 'Egasi rolini berib bo''lmaydi'; end if;
  select id into u from profillar where telefon = regexp_replace(p_telefon, '\D', '', 'g');
  if u is null then raise exception 'Bu raqam bilan foydalanuvchi topilmadi: avval u ro''yxatdan o''tsin'; end if;
  insert into azoliklar(korxona_id, user_id, rol) values (k, u, p_rol)
    on conflict (korxona_id, user_id) do update set rol = excluded.rol, faol = true;
end $$;

-- Keyingi hujjat raqami: B-0001, B-0002 ... har korxonada alohida
create or replace function keyingi_raqam(k uuid, p_turi text, p_prefiks text) returns text
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not azomi(k) then raise exception 'Ruxsat yo''q'; end if;
  insert into hujjat_hisoblagich(korxona_id, turi, oxirgi) values (k, p_turi, 1)
    on conflict (korxona_id, turi) do update set oxirgi = hujjat_hisoblagich.oxirgi + 1
    returning oxirgi into n;
  return p_prefiks || '-' || lpad(n::text, 4, '0');
end $$;

-- Buyurtmani storno qilish: o'chirmaydi, teskari hujjat yozadi
create or replace function buyurtma_storno(b uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare r buyurtmalar; s uuid;
begin
  select * into r from buyurtmalar where id = b;
  if r.id is null or not rol_bormi(r.korxona_id, array['egasi','rejachi']::rol[]) then
    raise exception 'Ruxsat yo''q';
  end if;
  if r.holat = 'storno' then raise exception 'Bu buyurtma allaqachon storno qilingan'; end if;
  update buyurtmalar set holat = 'storno' where id = b;
  insert into buyurtmalar(korxona_id, raqam, mijoz_id, artikul_id, miqdor_kg, muddat, holat, storno_of)
  values (r.korxona_id, keyingi_raqam(r.korxona_id,'storno','S'), r.mijoz_id, r.artikul_id,
          r.miqdor_kg, r.muddat, 'storno', b)
  returning id into s;
  return s;
end $$;

-- Ro'yxatdan o'tganda profil avtomatik yaratiladi
create or replace function yangi_foydalanuvchi() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into profillar(id, ism, telefon)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'ism',''),
          nullif(regexp_replace(coalesce(new.raw_user_meta_data->>'telefon',''), '\D','','g'),''))
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists auth_yangi_foydalanuvchi on auth.users;
create trigger auth_yangi_foydalanuvchi after insert on auth.users
  for each row execute function yangi_foydalanuvchi();

-- Audit: har o'zgarish yoziladi, audit jadvali faqat qo'shiladi
create or replace function audit_yoz() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into audit(korxona_id, jadval, amal, qator_id, oldingi, yangi)
  values (new.korxona_id, tg_table_name, tg_op, new.id,
          case when tg_op = 'UPDATE' then to_jsonb(old) end, to_jsonb(new));
  return new;
end $$;

do $$ declare t text; begin
  foreach t in array array['mashinalar','buyurtmalar','mijozlar','artikullar','sexlar','filiallar'] loop
    execute format('drop trigger if exists %1$s_audit on %1$s', t);
    execute format('create trigger %1$s_audit after insert or update on %1$s for each row execute function audit_yoz()', t);
  end loop;
end $$;

-- Hech kim buyurtma yoki auditni o'chira olmaydi
create or replace function ochirish_taqiq() returns trigger language plpgsql as $$
begin raise exception 'O''chirib bo''lmaydi: storno hujjati yozing'; end $$;
drop trigger if exists buyurtma_ochirilmaydi on buyurtmalar;
create trigger buyurtma_ochirilmaydi before delete on buyurtmalar for each row execute function ochirish_taqiq();
drop trigger if exists audit_ochirilmaydi on audit;
create trigger audit_ochirilmaydi before delete or update on audit for each row execute function ochirish_taqiq();

-- =====================================================================
-- RLS: qator darajasidagi himoya
-- =====================================================================
alter table korxonalar         enable row level security;
alter table profillar          enable row level security;
alter table azoliklar          enable row level security;
alter table filiallar          enable row level security;
alter table sexlar             enable row level security;
alter table mashinalar         enable row level security;
alter table mijozlar           enable row level security;
alter table artikullar         enable row level security;
alter table buyurtmalar        enable row level security;
alter table hujjat_hisoblagich enable row level security;
alter table audit              enable row level security;

-- Eski siyosatlarni tozalash (fayl qayta ishga tushsa)
do $$ declare p record; begin
  for p in select policyname, tablename from pg_policies where schemaname = 'public' loop
    execute format('drop policy %I on %I', p.policyname, p.tablename);
  end loop;
end $$;

create policy korxona_kor on korxonalar for select using (azomi(id));
create policy korxona_ozgartir on korxonalar for update
  using (rol_bormi(id, array['egasi']::rol[]))
  with check (rol_bormi(id, array['egasi']::rol[]));

create policy profil_ozi on profillar for select using (
  id = auth.uid() or exists (
    select 1 from azoliklar a1 join azoliklar a2 on a1.korxona_id = a2.korxona_id
    where a1.user_id = auth.uid() and a2.user_id = profillar.id));
create policy profil_tahrir on profillar for update using (id = auth.uid()) with check (id = auth.uid());

create policy azo_kor on azoliklar for select using (azomi(korxona_id));
create policy azo_egasi on azoliklar for update
  using (rol_bormi(korxona_id, array['egasi']::rol[]))
  with check (rol_bormi(korxona_id, array['egasi']::rol[]));

-- Tuzilma va ma'lumotnomalar: hamma a'zo ko'radi, egasi va rejachi o'zgartiradi
do $$ declare t text; begin
  foreach t in array array['filiallar','sexlar','mashinalar','mijozlar','artikullar'] loop
    execute format('create policy %1$s_kor on %1$s for select using (azomi(korxona_id))', t);
    execute format('create policy %1$s_qosh on %1$s for insert with check (rol_bormi(korxona_id, array[''egasi'',''rejachi'']::rol[]))', t);
    execute format('create policy %1$s_tahrir on %1$s for update using (rol_bormi(korxona_id, array[''egasi'',''rejachi'']::rol[])) with check (rol_bormi(korxona_id, array[''egasi'',''rejachi'']::rol[]))', t);
  end loop;
end $$;

-- Master mashina holatini o'zgartira oladi (to'xtadi / ishlayapti)
create policy mashinalar_master on mashinalar for update
  using (rol_bormi(korxona_id, array['master']::rol[]))
  with check (rol_bormi(korxona_id, array['master']::rol[]));

create policy buyurtmalar_kor on buyurtmalar for select using (azomi(korxona_id));
create policy buyurtmalar_qosh on buyurtmalar for insert
  with check (rol_bormi(korxona_id, array['egasi','rejachi']::rol[]) and holat <> 'storno');
create policy buyurtmalar_tahrir on buyurtmalar for update
  using (rol_bormi(korxona_id, array['egasi','rejachi']::rol[]) and holat <> 'storno')
  with check (rol_bormi(korxona_id, array['egasi','rejachi']::rol[]) and holat <> 'storno');

create policy audit_kor on audit for select using (rol_bormi(korxona_id, array['egasi','rejachi','buxgalter']::rol[]));

-- hujjat_hisoblagich: to'g'ridan-to'g'ri hech kim tegmaydi, faqat keyingi_raqam() orqali

-- O'chirish huquqi umuman yo'q (Supabase odatda hammasini beradi, shuning uchun aniq olib tashlaymiz)
revoke delete on buyurtmalar, audit, hujjat_hisoblagich from anon, authenticated;
revoke insert, update on audit, hujjat_hisoblagich from anon, authenticated;

-- Funksiyalarni faqat tizimga kirganlar chaqiradi
revoke all on function korxona_ochish(text) from public, anon;
revoke all on function xodim_qoshish(uuid, text, rol) from public, anon;
revoke all on function keyingi_raqam(uuid, text, text) from public, anon;
revoke all on function buyurtma_storno(uuid) from public, anon;
grant execute on function korxona_ochish(text) to authenticated;
grant execute on function xodim_qoshish(uuid, text, rol) to authenticated;
grant execute on function keyingi_raqam(uuid, text, text) to authenticated;
grant execute on function buyurtma_storno(uuid) to authenticated;
grant execute on function mening_rolim(uuid) to authenticated;
