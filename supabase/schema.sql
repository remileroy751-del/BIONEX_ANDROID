-- BIONEX GLOBAL STOCKS | Supabase PostgreSQL schema
-- Run in Supabase SQL Editor. Never put the service_role key in the desktop app.
-- pgcrypto functions (crypt/gen_salt) are resolved through public,extensions.
-- Supabase installs pgcrypto in the `extensions` schema on many projects.
-- Include both common schemas in the function search_path below.
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

do $$ begin
  create type public.bionex_role as enum ('super_admin','admin','agent');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.stock_movement_type as enum ('initial_entry','allocation','sale','adjustment','return');
exception when duplicate_object then null; end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text unique,
  full_name text not null default '',
  phone text not null default '',
  role public.bionex_role not null default 'agent',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  sku text not null unique,
  name text not null unique,
  image_path text,
  unit_price numeric(14,2) not null default 0 check (unit_price >= 0),
  agent_commission numeric(14,2) not null default 0 check (agent_commission >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.stock_balances (
  owner_id uuid not null references public.profiles(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity integer not null default 0 check (quantity >= 0),
  updated_at timestamptz not null default now(),
  primary key(owner_id, product_id)
);

create table if not exists public.stock_movements (
  id uuid primary key default gen_random_uuid(),
  movement_type public.stock_movement_type not null,
  product_id uuid not null references public.products(id),
  quantity integer not null check (quantity > 0),
  from_owner_id uuid references public.profiles(id),
  to_owner_id uuid references public.profiles(id),
  performed_by uuid not null references public.profiles(id),
  unit_price numeric(14,2),
  commission numeric(14,2) not null default 0,
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.access_codes (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null unique references public.profiles(id) on delete cascade,
  code_hash text not null,
  code_prefix char(1) not null check (code_prefix in ('A','B')),
  last_four text not null,
  is_active boolean not null default true,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  rotated_at timestamptz
);

create table if not exists public.registration_requests (
  id uuid primary key default gen_random_uuid(),
  full_name text not null,
  phone text not null,
  requested_role public.bionex_role not null default 'agent' check (requested_role in ('agent','admin')),
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  reviewed_by uuid references public.profiles(id),
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.invoices (
  id uuid primary key default gen_random_uuid(),
  invoice_number text not null unique,
  agent_id uuid not null references public.profiles(id),
  created_by uuid not null references public.profiles(id),
  customer_name text not null,
  customer_phone text not null,
  subtotal numeric(14,2) not null default 0,
  total_commission numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '90 days')
);

create table if not exists public.invoice_items (
  id uuid primary key default gen_random_uuid(),
  invoice_id uuid not null references public.invoices(id) on delete cascade,
  product_id uuid not null references public.products(id),
  quantity integer not null check (quantity > 0),
  unit_price numeric(14,2) not null,
  commission_per_unit numeric(14,2) not null default 0,
  line_total numeric(14,2) generated always as (quantity * unit_price) stored
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id),
  recipient_id uuid references public.profiles(id), -- NULL means all active users
  body text not null,
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  expires_at timestamptz not null default (now() + interval '90 days')
);

create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null default '{}'::jsonb,
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now()
);

insert into public.products(sku,name,image_path) values
 ('BRV',E'Br\u00e9v\u00e9ll\u00e9','products/brevelle.jpg'),
 ('ELA','Elanvia','products/elanvia.jpg'),
 ('VEL',E'V\u00e9loura','products/veloura.jpg')
on conflict (sku) do update set name=excluded.name, image_path=excluded.image_path;

create or replace function public.current_role() returns public.bionex_role
language sql stable security definer set search_path=public as $$
 select role from public.profiles where id=auth.uid() and is_active=true;
$$;
create or replace function public.is_management() returns boolean
language sql stable security definer set search_path=public as $$
 select coalesce(public.current_role() in ('super_admin','admin'),false);
$$;

-- Create a profile automatically when a user is created in Supabase Auth.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path=public as $$
begin
 insert into public.profiles(id,email,full_name,phone,role)
 values(new.id,new.email,coalesce(new.raw_user_meta_data->>'full_name',''),coalesce(new.raw_user_meta_data->>'phone',''),'agent')
 on conflict(id) do nothing;
 return new;
end; $$;
drop trigger if exists on_auth_user_created_bionex on auth.users;
create trigger on_auth_user_created_bionex after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Atomic stock allocation: manager transfers stock from their own central balance to an agent/admin.
create or replace function public.allocate_stock(p_recipient uuid,p_product uuid,p_quantity integer,p_note text default null)
returns void language plpgsql security definer set search_path=public as $$
declare v_actor uuid:=auth.uid(); v_role public.bionex_role;
begin
 if v_actor is null or not public.is_management() then raise exception E'Acc\u00e8s r\u00e9serv\u00e9 \u00e0 la gestion'; end if;
 if p_quantity <= 0 then raise exception E'Quantit\u00e9 invalide'; end if;
 select role into v_role from public.profiles where id=p_recipient and is_active=true;
 if v_role is null then raise exception E'Destinataire introuvable ou bloqu\u00e9'; end if;
 insert into public.stock_balances(owner_id,product_id,quantity) values(v_actor,p_product,0) on conflict do nothing;
 update public.stock_balances set quantity=quantity-p_quantity,updated_at=now()
  where owner_id=v_actor and product_id=p_product and quantity>=p_quantity;
 if not found then raise exception 'Stock central insuffisant'; end if;
 insert into public.stock_balances(owner_id,product_id,quantity) values(p_recipient,p_product,p_quantity)
 on conflict(owner_id,product_id) do update set quantity=public.stock_balances.quantity+excluded.quantity,updated_at=now();
 insert into public.stock_movements(movement_type,product_id,quantity,from_owner_id,to_owner_id,performed_by,note)
 values('allocation',p_product,p_quantity,v_actor,p_recipient,v_actor,p_note);
end; $$;

-- Initial stock entry by management, including selling price and agent commission.
create or replace function public.enter_stock(p_product uuid,p_quantity integer,p_unit_price numeric,p_commission numeric)
returns void language plpgsql security definer set search_path=public as $$
declare v_actor uuid:=auth.uid();
begin
 if v_actor is null or not public.is_management() then raise exception E'Acc\u00e8s r\u00e9serv\u00e9 \u00e0 la gestion'; end if;
 if p_quantity<=0 or p_unit_price<0 or p_commission<0 or p_commission>p_unit_price then raise exception 'Valeurs invalides'; end if;
 update public.products set unit_price=p_unit_price,agent_commission=p_commission where id=p_product;
 insert into public.stock_balances(owner_id,product_id,quantity) values(v_actor,p_product,p_quantity)
 on conflict(owner_id,product_id) do update set quantity=public.stock_balances.quantity+excluded.quantity,updated_at=now();
 insert into public.stock_movements(movement_type,product_id,quantity,to_owner_id,performed_by,unit_price,commission)
 values('initial_entry',p_product,p_quantity,v_actor,v_actor,p_unit_price,p_commission);
end; $$;

-- Sales always debit the selected agent's stock, including sales entered by management.
create or replace function public.create_invoice(p_agent uuid,p_customer_name text,p_customer_phone text,p_items jsonb)
returns uuid language plpgsql security definer set search_path=public as $$
declare v_actor uuid:=auth.uid(); v_role public.bionex_role; v_invoice uuid; v_number text; it jsonb; v_pid uuid; v_qty integer; v_price numeric; v_comm numeric; v_total numeric:=0; v_comm_total numeric:=0;
begin
 if v_actor is null then raise exception 'Connexion requise'; end if;
 select role into v_role from public.profiles where id=v_actor and is_active=true;
 if v_role='agent' and p_agent<>v_actor then raise exception E'Acc\u00e8s interdit'; end if;
 if v_role not in ('agent','admin','super_admin') then raise exception E'Acc\u00e8s interdit'; end if;
 if v_role in ('admin','super_admin') and not exists(select 1 from public.profiles where id=p_agent and is_active=true and role='agent') then raise exception E'S\u00e9lectionnez un agent actif'; end if;
 if coalesce(length(trim(p_customer_name)),0)=0 or jsonb_array_length(p_items)=0 then raise exception E'Informations de facture incompl\u00e8tes'; end if;
 v_number:='BGS-'||to_char(now(),'YYYYMMDD-HH24MISS')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,5));
 insert into public.invoices(invoice_number,agent_id,created_by,customer_name,customer_phone) values(v_number,p_agent,v_actor,trim(p_customer_name),coalesce(p_customer_phone,'')) returning id into v_invoice;
 for it in select * from jsonb_array_elements(p_items) loop
  v_pid:=(it->>'product_id')::uuid; v_qty:=(it->>'quantity')::integer;
  if v_qty<=0 then raise exception E'Quantit\u00e9 invalide'; end if;
  select unit_price,agent_commission into v_price,v_comm from public.products where id=v_pid and is_active=true;
  if v_price is null then raise exception 'Produit introuvable'; end if;
  update public.stock_balances set quantity=quantity-v_qty,updated_at=now() where owner_id=p_agent and product_id=v_pid and quantity>=v_qty;
  if not found then raise exception 'Stock agent insuffisant pour %',v_pid; end if;
  insert into public.invoice_items(invoice_id,product_id,quantity,unit_price,commission_per_unit) values(v_invoice,v_pid,v_qty,v_price,v_comm);
  insert into public.stock_movements(movement_type,product_id,quantity,from_owner_id,performed_by,unit_price,commission,note)
  values('sale',v_pid,v_qty,p_agent,v_actor,v_price,v_comm,'Facture '||v_number);
  v_total:=v_total+(v_qty*v_price); v_comm_total:=v_comm_total+(v_qty*v_comm);
 end loop;
 update public.invoices set subtotal=v_total,total_commission=v_comm_total where id=v_invoice;
 return v_invoice;
end; $$;

-- Management code creation is performed through the Edge Function (service role only).
-- Hashing helper is intentionally not exposed to anon/authenticated clients.
create or replace function public.cleanup_expired_records() returns void
language plpgsql security definer set search_path=public as $$
begin
 delete from public.invoice_items where invoice_id in (select id from public.invoices where expires_at<now());
 delete from public.invoices where expires_at<now();
 delete from public.messages where expires_at<now();
end; $$;

-- Commission history: one row per invoice line, with immutable commission snapshot.
-- The beneficiary is always the owner of the agent stock sold, even when a manager records the invoice.
create index if not exists invoices_agent_created_idx on public.invoices(agent_id, created_at desc);
create index if not exists invoice_items_invoice_idx on public.invoice_items(invoice_id);
create or replace view public.commission_entries
with (security_invoker = true) as
select
  i.id as invoice_id,
  i.invoice_number,
  i.agent_id,
  ap.full_name as agent_name,
  cp.full_name as created_by_name,
  i.created_at,
  i.customer_name,
  p.name as product_name,
  ii.quantity,
  ii.commission_per_unit,
  (ii.quantity * ii.commission_per_unit)::numeric(14,2) as commission_amount
from public.invoices i
join public.invoice_items ii on ii.invoice_id = i.id
join public.products p on p.id = ii.product_id
left join public.profiles ap on ap.id = i.agent_id
left join public.profiles cp on cp.id = i.created_by;
grant select on public.commission_entries to authenticated;

alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.stock_balances enable row level security;
alter table public.stock_movements enable row level security;
alter table public.access_codes enable row level security;
alter table public.registration_requests enable row level security;
alter table public.invoices enable row level security;
alter table public.invoice_items enable row level security;
alter table public.messages enable row level security;
alter table public.app_settings enable row level security;

drop policy if exists "profiles self or management read" on public.profiles;
create policy "profiles self or management read" on public.profiles for select to authenticated
 using(id=auth.uid() or public.is_management());
-- Table privileges are distinct from RLS policies: authenticated users need SELECT.
grant usage on schema public to authenticated;
grant select on table public.profiles to authenticated;
drop policy if exists "products authenticated read" on public.products;
create policy "products authenticated read" on public.products for select to authenticated using(true);
drop policy if exists "management products update" on public.products;
create policy "management products update" on public.products for update to authenticated using(public.is_management()) with check(public.is_management());
drop policy if exists "stock self or management read" on public.stock_balances;
create policy "stock self or management read" on public.stock_balances for select to authenticated
 using(owner_id=auth.uid() or public.is_management());
drop policy if exists "movements own or management read" on public.stock_movements;
create policy "movements own or management read" on public.stock_movements for select to authenticated
 using(performed_by=auth.uid() or from_owner_id=auth.uid() or to_owner_id=auth.uid() or public.is_management());
drop policy if exists "access codes management read" on public.access_codes;
create policy "access codes management read" on public.access_codes for select to authenticated using(public.current_role() in ('super_admin','admin'));
drop policy if exists "registration submit" on public.registration_requests;
create policy "registration submit" on public.registration_requests for insert to anon,authenticated with check(status='pending');
drop policy if exists "registration management read update" on public.registration_requests;
create policy "registration management read update" on public.registration_requests for all to authenticated
 using(public.is_management()) with check(public.is_management());
drop policy if exists "invoices agent own or management" on public.invoices;
create policy "invoices agent own or management" on public.invoices for select to authenticated
 using(agent_id=auth.uid() or created_by=auth.uid() or public.is_management());
drop policy if exists "invoice items visible with invoice" on public.invoice_items;
create policy "invoice items visible with invoice" on public.invoice_items for select to authenticated
 using(exists(select 1 from public.invoices i where i.id=invoice_id and (i.agent_id=auth.uid() or i.created_by=auth.uid() or public.is_management())));
drop policy if exists "messages recipient or sender" on public.messages;
create policy "messages recipient or sender" on public.messages for select to authenticated
 using(deleted_at is null and (sender_id=auth.uid() or recipient_id=auth.uid() or (recipient_id is null and exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active))));
drop policy if exists "management send messages" on public.messages;
create policy "management send messages" on public.messages for insert to authenticated with check(sender_id=auth.uid() and public.is_management());
drop policy if exists "sender management soft delete" on public.messages;
create policy "sender management soft delete" on public.messages for update to authenticated using(sender_id=auth.uid() and public.is_management()) with check(sender_id=auth.uid());
drop policy if exists "settings read" on public.app_settings;
create policy "settings read" on public.app_settings for select to authenticated using(true);
drop policy if exists "settings management" on public.app_settings;
create policy "settings management" on public.app_settings for all to authenticated using(public.current_role()='super_admin') with check(public.current_role()='super_admin');

grant execute on function public.allocate_stock(uuid,uuid,integer,text) to authenticated;
grant execute on function public.enter_stock(uuid,integer,numeric,numeric) to authenticated;
grant execute on function public.create_invoice(uuid,text,text,jsonb) to authenticated;
revoke all on function public.cleanup_expired_records() from public, anon, authenticated;

-- IMPORTANT: after creating the first Auth user, promote it using the one-time SQL below.
-- update public.profiles set role='super_admin', full_name='BIONEX GLOBAL STOCKS' where email='bionexglobalburkina@gmail.com';
-- Schedule cleanup_expired_records() daily using Supabase Cron (pg_cron) if enabled.

-- Internal RPCs used only by Edge Functions running with the service_role key.
create or replace function public.bionex_create_access_code(p_profile uuid,p_code text,p_prefix text,p_creator uuid)
returns void language plpgsql security definer set search_path=public,extensions as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Service role required'; end if;
 insert into public.access_codes(profile_id,code_hash,code_prefix,last_four,created_by)
 values(p_profile,crypt(upper(p_code),gen_salt('bf')),p_prefix,right(upper(p_code),4),p_creator)
 on conflict(profile_id) do update set code_hash=excluded.code_hash,code_prefix=excluded.code_prefix,last_four=excluded.last_four,is_active=true,created_by=excluded.created_by,rotated_at=now();
end; $$;
create or replace function public.bionex_lookup_access_code(p_code text)
returns table(user_id uuid,email text,is_active boolean) language sql security definer set search_path=public,extensions as $$
 select p.id,p.email,(p.is_active and ac.is_active)
 from public.access_codes ac join public.profiles p on p.id=ac.profile_id
 where ac.code_hash=crypt(upper(p_code),ac.code_hash) limit 1;
$$;
revoke all on function public.bionex_create_access_code(uuid,text,text,uuid) from public,anon,authenticated;
revoke all on function public.bionex_lookup_access_code(text) from public,anon,authenticated;
grant execute on function public.bionex_create_access_code(uuid,text,text,uuid) to service_role;
grant execute on function public.bionex_lookup_access_code(text) to service_role;

-- Enable live change events for the main tables (Realtime must also be enabled in the Supabase dashboard).
do $$ begin
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='stock_balances') then alter publication supabase_realtime add table public.stock_balances; end if;
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='profiles') then alter publication supabase_realtime add table public.profiles; end if;
 if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='messages') then alter publication supabase_realtime add table public.messages; end if;
end $$;


-- BIONEX GLOBAL STOCKS : correctif complet des permissions
-- Supabase > SQL Editor : coller TOUT le fichier puis "Run". Peut être relancé sans risque.
-- Prérequis : schema.sql déjà exécuté. RLS reste activé. Comptes, stocks, factures et codes existants restent valables.
begin;

grant usage on schema public to anon, authenticated, service_role;

-- Fonctions Edge (clé service_role, côté serveur uniquement)
grant select, insert, update, delete on table
  public.profiles, public.products, public.stock_balances, public.stock_movements,
  public.access_codes, public.registration_requests, public.invoices,
  public.invoice_items, public.messages, public.app_settings
  to service_role;

-- Application (utilisateur connecté) : uniquement le nécessaire
grant select on table
  public.profiles, public.products, public.stock_balances, public.stock_movements,
  public.invoices, public.invoice_items, public.commission_entries
  to authenticated;
grant update on table public.products to authenticated;
grant select, insert, update on table
  public.messages, public.registration_requests, public.app_settings
  to authenticated;

-- Formulaire "Demande d'accès" (personne non connectée) : ajout seulement
grant insert on table public.registration_requests to anon;

-- Sécurité : last_four contenait le code complet en clair ; on ne garde que la 1re lettre (A ou B)
create or replace function public.bionex_create_access_code(p_profile uuid,p_code text,p_prefix text,p_creator uuid)
returns void language plpgsql security definer set search_path=public,extensions as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Service role required'; end if;
 insert into public.access_codes(profile_id,code_hash,code_prefix,last_four,created_by)
 values(p_profile,crypt(upper(p_code),gen_salt('bf')),p_prefix,p_prefix,p_creator)
 on conflict(profile_id) do update set code_hash=excluded.code_hash,code_prefix=excluded.code_prefix,last_four=excluded.last_four,is_active=true,created_by=excluded.created_by,rotated_at=now();
end; $$;
update public.access_codes set last_four=code_prefix;
revoke select on public.access_codes from anon, authenticated;
revoke select (id, profile_id, code_prefix, last_four, is_active, created_at) on public.access_codes from authenticated;

-- Fonctions utilisées par les règles RLS et par l'application
grant execute on function public.current_role() to authenticated;
grant execute on function public.is_management() to authenticated;
grant execute on function public.allocate_stock(uuid,uuid,integer,text) to authenticated;
grant execute on function public.enter_stock(uuid,integer,numeric,numeric) to authenticated;
grant execute on function public.create_invoice(uuid,text,text,jsonb) to authenticated;
grant execute on function public.bionex_create_access_code(uuid,text,text,uuid) to service_role;
grant execute on function public.bionex_lookup_access_code(text) to service_role;

-- Suppression de messages par le Super Admin (bloquée par les anciennes règles)
drop policy if exists "messages recipient or sender" on public.messages;
create policy "messages recipient or sender" on public.messages for select to authenticated
  using (
    public.current_role() = 'super_admin'
    or (deleted_at is null and (sender_id = auth.uid() or recipient_id = auth.uid()
        or (recipient_id is null and public.current_role() is not null)))
  );
drop policy if exists "sender management soft delete" on public.messages;
create policy "sender management soft delete" on public.messages for update to authenticated
  using (public.current_role() = 'super_admin')
  with check (public.current_role() = 'super_admin');

-- Profil du Super Admin : créé ou réparé à partir du compte Authentication
insert into public.profiles (id, email, full_name, role, is_active)
select id, email, 'BIONEX GLOBAL STOCKS', 'super_admin'::public.bionex_role, true
from auth.users
where lower(email) = 'bionexglobalburkina@gmail.com'
on conflict (id) do update
  set role = 'super_admin'::public.bionex_role, is_active = true, updated_at = now();

notify pgrst, 'reload schema';
commit;

-- Résultat attendu : une ligne, role = super_admin, is_active = true
select email, role, is_active from public.profiles
where lower(email) = 'bionexglobalburkina@gmail.com';

-- BIONEX : conserver les codes d'acces pour pouvoir les redonner
-- Supabase > SQL Editor : coller tout puis Run.
begin;

-- Table privee : aucune lecture directe par l'application, seule la fonction manage-access y accede
create table if not exists public.access_code_secrets (
  profile_id uuid primary key references public.profiles(id) on delete cascade,
  code text not null,
  updated_at timestamptz not null default now()
);
alter table public.access_code_secrets enable row level security;
revoke all on public.access_code_secrets from anon, authenticated;
grant select, insert, update, delete on public.access_code_secrets to service_role;

create or replace function public.bionex_create_access_code(p_profile uuid,p_code text,p_prefix text,p_creator uuid)
returns void language plpgsql security definer set search_path=public,extensions as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Service role required'; end if;
 insert into public.access_codes(profile_id,code_hash,code_prefix,last_four,created_by)
 values(p_profile,crypt(upper(p_code),gen_salt('bf')),p_prefix,p_prefix,p_creator)
 on conflict(profile_id) do update set code_hash=excluded.code_hash,code_prefix=excluded.code_prefix,last_four=excluded.last_four,is_active=true,created_by=excluded.created_by,rotated_at=now();
 insert into public.access_code_secrets(profile_id,code) values(p_profile,upper(p_code))
 on conflict(profile_id) do update set code=excluded.code,updated_at=now();
end; $$;

notify pgrst, 'reload schema';
commit;

-- BIONEX V4 : conditions d'utilisation, recus de sortie de stock, nom sur les recus
-- Supabase > SQL Editor : coller tout puis Run (une seule fois suffit, relance possible).
begin;

-- 1. Acceptation des conditions a l'inscription
alter table public.registration_requests add column if not exists terms_accepted_at timestamptz;
alter table public.registration_requests add column if not exists terms_version text;
drop policy if exists "registration submit" on public.registration_requests;
create policy "registration submit" on public.registration_requests for insert to anon, authenticated
  with check (status='pending' and terms_accepted_at is not null
    and full_name !~ '[<>"&]' and phone ~ '^[0-9+() .-]{6,25}$');

-- 2. Recus de sortie de stock
create sequence if not exists public.delivery_note_seq;
create table if not exists public.delivery_notes (
  id uuid primary key default gen_random_uuid(),
  note_number text not null unique,
  recipient_id uuid references public.profiles(id) on delete set null,
  recipient_name text not null,
  recipient_phone text not null,
  issuer_id uuid references public.profiles(id) on delete set null,
  issuer_name text not null,
  issuer_role public.bionex_role not null,
  items jsonb not null,
  total_quantity integer not null,
  note text,
  created_at timestamptz not null default now()
);
alter table public.delivery_notes enable row level security;
drop policy if exists "delivery notes read" on public.delivery_notes;
create policy "delivery notes read" on public.delivery_notes for select to authenticated
  using (public.current_role()='super_admin' or issuer_id=auth.uid() or recipient_id=auth.uid());
revoke all on public.delivery_notes from anon, authenticated;
grant select on public.delivery_notes to authenticated;
grant select, insert, update, delete on public.delivery_notes to service_role;

create or replace function public.allocate_stock_bon(p_recipient uuid, p_items jsonb, p_note text default null)
returns uuid language plpgsql security definer set search_path=public as $$
declare v_actor public.profiles; v_dest public.profiles; it record; v_lines jsonb:='[]'; v_total integer:=0; v_id uuid;
begin
 select * into v_actor from public.profiles where id=auth.uid() and is_active;
 if v_actor.id is null or v_actor.role not in ('super_admin','admin') then raise exception E'Acc\u00e8s r\u00e9serv\u00e9'; end if;
 select * into v_dest from public.profiles where id=p_recipient and is_active;
 if v_dest.id is null or v_dest.id=v_actor.id then raise exception E'B\u00e9n\u00e9ficiaire invalide'; end if;
 for it in
   select p.id, p.name, sum((x->>'quantity')::integer)::integer as qty
   from jsonb_array_elements(p_items) x join public.products p on p.id=(x->>'product_id')::uuid
   group by p.id, p.name order by p.name
 loop
   if it.qty is null or it.qty<=0 then raise exception E'Quantit\u00e9 invalide'; end if;
   perform public.allocate_stock(p_recipient, it.id, it.qty, p_note);
   v_lines := v_lines || jsonb_build_object('name', it.name, 'quantity', it.qty);
   v_total := v_total + it.qty;
 end loop;
 if v_total=0 then raise exception 'Ajoutez au moins un produit'; end if;
 insert into public.delivery_notes(note_number,recipient_id,recipient_name,recipient_phone,issuer_id,issuer_name,issuer_role,items,total_quantity,note)
 values('BS-'||to_char(now(),'YYYYMMDD')||'-'||lpad(nextval('public.delivery_note_seq')::text,4,'0'),
   v_dest.id, v_dest.full_name, v_dest.phone, v_actor.id, v_actor.full_name, v_actor.role, v_lines, v_total, nullif(trim(p_note),''))
 returning id into v_id;
 return v_id;
end; $$;
revoke all on function public.allocate_stock_bon(uuid,jsonb,text) from public, anon;
grant execute on function public.allocate_stock_bon(uuid,jsonb,text) to authenticated;
-- Toute sortie de stock doit desormais produire un recu
revoke execute on function public.allocate_stock(uuid,uuid,integer,text) from public, anon, authenticated;

-- 3. Nom du Super Admin / Admin affiche sur les recus
create or replace function public.set_my_name(p_name text)
returns void language plpgsql security definer set search_path=public as $$
begin
 if not coalesce(public.is_management(),false) then raise exception E'Acc\u00e8s r\u00e9serv\u00e9'; end if;
 if length(trim(p_name))<3 or p_name ~ '[<>"&]' then raise exception 'Nom invalide'; end if;
 update public.profiles set full_name=trim(p_name), updated_at=now() where id=auth.uid();
end; $$;
revoke all on function public.set_my_name(text) from public, anon;
grant execute on function public.set_my_name(text) to authenticated;

notify pgrst, 'reload schema';
commit;
