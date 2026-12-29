-- BIONEX : noms des produits et messages accentues (fichier 100 % ASCII)
-- Supabase > SQL Editor : coller tout puis Run.
begin;

update public.products set name = E'Br\u00e9v\u00e9ll\u00e9' where sku='BRV';
update public.products set name = 'Elanvia' where sku='ELA';
update public.products set name = E'V\u00e9loura' where sku='VEL';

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

commit;

select sku, name from public.products order by sku;
