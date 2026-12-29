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
