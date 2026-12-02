-- FindIT School: reforço RLS e privilégios (scope freeze)
-- Projeto Supabase: FindIt School
-- Aplicado na base de dados de produção em 2026-12-02.
-- Mantém leitura pública do catálogo/fotografias e escrita limitada a perfis autorizados.
begin;

create or replace function private.current_user_has_role(allowed_roles text[])
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public, auth
as $$
  select exists (
    select 1 from public.utilizadores u
    where u.id = (select auth.uid())
      and u.cargo = any (allowed_roles)
  );
$$;

revoke all on function private.current_user_has_role(text[]) from public, anon;
grant usage on schema private to authenticated;
grant execute on function private.current_user_has_role(text[]) to authenticated;

alter table public.objetos enable row level security;
alter table public.contactos_email enable row level security;
alter table public.reclamacoes enable row level security;
alter table public.utilizadores enable row level security;
alter table public.pedidos_registo enable row level security;

drop policy if exists "Catálogo público para leitura" on public.objetos;
drop policy if exists "Staff insere objetos" on public.objetos;
drop policy if exists "Staff atualiza objetos" on public.objetos;
drop policy if exists "Staff elimina objetos" on public.objetos;
drop policy if exists "Administradores gerem contactos" on public.contactos_email;
drop policy if exists "Staff gere contactos" on public.contactos_email;
drop policy if exists "Public can submit claims" on public.reclamacoes;
drop policy if exists "Staff can decide claims" on public.reclamacoes;
drop policy if exists "Staff can read claims" on public.reclamacoes;
drop policy if exists "Staff consulta reclamacoes" on public.reclamacoes;
drop policy if exists "Utilizadores veem o proprio perfil" on public.utilizadores;
drop policy if exists "Administradores gerem utilizadores" on public.utilizadores;
drop policy if exists "Administradores atualizam pedidos de registo" on public.pedidos_registo;
drop policy if exists "Administradores consultam pedidos de registo" on public.pedidos_registo;

create policy "Catálogo público para leitura"
on public.objetos for select to anon, authenticated using (true);

create policy "Staff insere objetos"
on public.objetos for insert to authenticated
with check ((select private.current_user_has_role(array['admin','funcionario'])));

create policy "Staff atualiza objetos"
on public.objetos for update to authenticated
using ((select private.current_user_has_role(array['admin','funcionario'])))
with check ((select private.current_user_has_role(array['admin','funcionario'])));

create policy "Staff elimina objetos"
on public.objetos for delete to authenticated
using ((select private.current_user_has_role(array['admin','funcionario'])));

create policy "Staff gere contactos"
on public.contactos_email for all to authenticated
using ((select private.current_user_has_role(array['admin','funcionario'])))
with check ((select private.current_user_has_role(array['admin','funcionario'])));

create policy "Public can submit claims"
on public.reclamacoes for insert to anon, authenticated
with check (coalesce(estado, 'Pendente') = 'Pendente' and decidido_em is null and decidido_por is null);

create policy "Staff can read claims"
on public.reclamacoes for select to authenticated
using ((select private.current_user_has_role(array['admin','funcionario'])));

create policy "Staff can decide claims"
on public.reclamacoes for update to authenticated
using ((select private.current_user_has_role(array['admin','funcionario'])))
with check (
  (select private.current_user_has_role(array['admin','funcionario']))
  and estado in ('Pendente','Aprovado','Rejeitado')
);

create policy "Utilizadores veem o proprio perfil"
on public.utilizadores for select to authenticated
using (id = (select auth.uid()));

create policy "Administradores gerem utilizadores"
on public.utilizadores for all to authenticated
using ((select private.current_user_has_role(array['admin'])))
with check ((select private.current_user_has_role(array['admin'])));

create policy "Administradores gerem pedidos de registo"
on public.pedidos_registo for all to authenticated
using ((select private.current_user_has_role(array['admin'])))
with check ((select private.current_user_has_role(array['admin'])));

revoke all on table public.objetos from public, anon, authenticated;
grant select on table public.objetos to anon, authenticated;
grant insert, update, delete on table public.objetos to authenticated;

revoke all on table public.contactos_email from public, anon, authenticated;
grant select, insert, update, delete on table public.contactos_email to authenticated;
grant usage, select on sequence public.contactos_email_id_seq to authenticated;

revoke all on table public.reclamacoes from public, anon, authenticated;
grant insert on table public.reclamacoes to anon, authenticated;
grant select, update on table public.reclamacoes to authenticated;
grant usage, select on sequence public.reclamacoes_id_seq to anon, authenticated;

revoke all on table public.utilizadores from public, anon, authenticated;
grant select, insert, update, delete on table public.utilizadores to authenticated;

revoke all on table public.pedidos_registo from public, anon, authenticated;
grant select, insert, update, delete on table public.pedidos_registo to authenticated;

revoke all on table private.staff_registration_codes from public, anon, authenticated;

revoke all on function public.generate_staff_registration_code() from public, anon;
grant execute on function public.generate_staff_registration_code() to authenticated;
revoke all on function public.decidir_pedido_registo(uuid, boolean) from public, anon;
grant execute on function public.decidir_pedido_registo(uuid, boolean) to authenticated;

drop policy if exists "Permitir leitura de objetos" on storage.objects;
drop policy if exists "Staff envia fotografias de objetos" on storage.objects;
drop policy if exists "Staff elimina fotografias de objetos" on storage.objects;

create policy "Permitir leitura de objetos"
on storage.objects for select to anon, authenticated
using (bucket_id = 'objetos');

create policy "Staff envia fotografias de objetos"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'objetos'
  and (select private.current_user_has_role(array['admin','funcionario']))
);

create policy "Staff elimina fotografias de objetos"
on storage.objects for delete to authenticated
using (
  bucket_id = 'objetos'
  and (select private.current_user_has_role(array['admin','funcionario']))
);

update storage.buckets
set public = true, file_size_limit = 5242880,
    allowed_mime_types = array['image/jpeg','image/png','image/webp']
where id = 'objetos';

commit;

-- Endurecimento adicional das funções RPC privilegiadas.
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
