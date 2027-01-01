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
