-- FindIT School: reduzir superfície de funções SECURITY DEFINER expostas.
-- A função de decisão passa a SECURITY INVOKER e depende das políticas RLS de admin.
-- A escrita de códigos temporários fica numa função privada fora do schema exposto.
begin;

create or replace function public.decidir_pedido_registo(pedido_id uuid, aprovar boolean)
returns void
language plpgsql
security invoker
set search_path = pg_catalog, public, auth
as $$
declare
  v_pedido public.pedidos_registo%rowtype;
begin
  if not private.current_user_has_role(array['admin']) then
    raise exception 'Apenas um administrador pode decidir pedidos.';
  end if;
  select * into v_pedido from public.pedidos_registo where id = pedido_id for update;
  if not found then raise exception 'Pedido não encontrado.'; end if;
  if v_pedido.estado <> 'pendente' then raise exception 'Este pedido já foi decidido.'; end if;

  if aprovar then
    insert into public.utilizadores(id, email, cargo)
    values (v_pedido.utilizador_id, v_pedido.email, 'funcionario')
    on conflict (id) do update set email = excluded.email, cargo = 'funcionario';
    update public.pedidos_registo
    set estado = 'aprovado', decidido_em = now(), decidido_por = auth.uid()
    where id = pedido_id;
  else
    update public.pedidos_registo
    set estado = 'rejeitado', decidido_em = now(), decidido_por = auth.uid()
    where id = pedido_id;
  end if;
end;
$$;

create or replace function private.generate_staff_registration_code_internal()
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions, auth
as $$
declare v_code text;
begin
  if not private.current_user_has_role(array['admin']) then
    raise exception 'Apenas um administrador pode gerar códigos.';
  end if;
  delete from private.staff_registration_codes where id is not null;
  v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16));
  insert into private.staff_registration_codes(code_hash, created_by, expires_at)
  values (extensions.digest(convert_to(v_code, 'UTF8'), 'sha256'), auth.uid(), now() + interval '3 minutes');
  return v_code;
end;
$$;

revoke all on function private.generate_staff_registration_code_internal() from public, anon;
grant execute on function private.generate_staff_registration_code_internal() to authenticated;

create or replace function public.generate_staff_registration_code()
returns text
language sql
security invoker
set search_path = pg_catalog, private
as $$ select private.generate_staff_registration_code_internal(); $$;

revoke all on function public.generate_staff_registration_code() from public, anon;
grant execute on function public.generate_staff_registration_code() to authenticated;

commit;
