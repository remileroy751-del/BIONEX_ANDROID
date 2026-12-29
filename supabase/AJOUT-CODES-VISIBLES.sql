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
