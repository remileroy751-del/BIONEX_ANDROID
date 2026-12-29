-- BIONEX GLOBAL STOCKS - Réparation du profil Super Admin
-- À exécuter dans Supabase > SQL Editor.
-- Remplacer l'adresse ci-dessous par l'adresse EXACTE du compte Super Admin
-- déjà créé dans Supabase Authentication > Users.
do $$
declare
  v_email text := 'REMPLACER_PAR_EMAIL_SUPER_ADMIN';
  v_user_id uuid;
begin
  select id into v_user_id
  from auth.users
  where lower(email) = lower(v_email)
  limit 1;

  if v_user_id is null then
    raise exception 'Aucun utilisateur Supabase Auth trouvé pour %', v_email;
  end if;

  insert into public.profiles(id, email, full_name, role, is_active)
  select u.id, u.email,
         coalesce(u.raw_user_meta_data->>'full_name', 'Super Admin'),
         'super_admin'::public.bionex_role, true
  from auth.users u
  where u.id = v_user_id
  on conflict (id) do update
    set email = excluded.email,
        role = 'super_admin'::public.bionex_role,
        is_active = true,
        updated_at = now();
end $$;

-- Vérification : doit afficher le compte avec role=super_admin et is_active=true.
select id, email, full_name, role, is_active
from public.profiles
where lower(email) = lower('REMPLACER_PAR_EMAIL_SUPER_ADMIN');
