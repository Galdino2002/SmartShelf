-- SmartShelf: one-time conversion of the existing schema and stored values from kg to g.
-- Safe to re-run: conversion runs only while the old column name still exists.
-- The connected Supabase project has already received this change.

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'prateleiras'
      and column_name = 'capacidade_kg'
  ) then
    alter table public.prateleiras rename column capacidade_kg to capacidade_g;
    update public.prateleiras set capacidade_g = capacidade_g * 1000;
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'produtos'
      and column_name = 'peso_unitario_kg'
  ) then
    alter table public.produtos rename column peso_unitario_kg to peso_unitario_g;
    update public.produtos set peso_unitario_g = peso_unitario_g * 1000;
  end if;

  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'leituras'
      and column_name = 'peso_kg'
  ) then
    alter table public.leituras rename column peso_kg to peso_g;
    update public.leituras set peso_g = peso_g * 1000;
  end if;
end;
$$;

alter table public.prateleiras alter column capacidade_g set default 5000.00;
alter table public.dispositivos alter column unidade set default 'g';
update public.dispositivos set unidade = 'g';

create or replace function public.processar_alertas_leitura()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  v_capacidade numeric;
  v_peso_unitario numeric;
  v_estoque_minimo integer;
  v_quantidade integer;
  v_tipo varchar;
  v_mensagem text;
begin
  select capacidade_g
    into v_capacidade
    from public.prateleiras
    where id = new.prateleira_id;

  if v_capacidade is not null and new.peso_g > v_capacidade then
    if not exists (
      select 1 from public.alertas
      where prateleira_id = new.prateleira_id
        and tipo = 'SOBREPESO'
        and resolvido = false
    ) then
      insert into public.alertas (prateleira_id, produto_id, tipo, mensagem)
      values (new.prateleira_id, new.produto_id, 'SOBREPESO',
        'Peso acima da capacidade configurada da prateleira.');
    end if;
  else
    update public.alertas
      set resolvido = true, resolvido_em = now()
      where prateleira_id = new.prateleira_id
        and tipo = 'SOBREPESO'
        and resolvido = false;
  end if;

  if new.produto_id is not null then
    select peso_unitario_g, estoque_minimo
      into v_peso_unitario, v_estoque_minimo
      from public.produtos
      where id = new.produto_id;

    if v_peso_unitario is not null and v_peso_unitario > 0 then
      v_quantidade := coalesce(
        new.quantidade_estimada,
        floor(new.peso_g / v_peso_unitario)::integer
      );

      if v_quantidade = 0 then
        v_tipo := 'PRATELEIRA_VAZIA';
        v_mensagem := 'Produto sem unidades estimadas na prateleira.';
      elsif v_quantidade <= coalesce(v_estoque_minimo, 0) then
        v_tipo := 'ESTOQUE_BAIXO';
        v_mensagem := 'Produto abaixo ou no limite do estoque mínimo.';
      else
        v_tipo := null;
      end if;

      if v_tipo is not null then
        if not exists (
          select 1 from public.alertas
          where prateleira_id = new.prateleira_id
            and produto_id = new.produto_id
            and tipo = v_tipo
            and resolvido = false
        ) then
          insert into public.alertas (prateleira_id, produto_id, tipo, mensagem)
          values (new.prateleira_id, new.produto_id, v_tipo, v_mensagem);
        end if;
      else
        update public.alertas
          set resolvido = true, resolvido_em = now()
          where prateleira_id = new.prateleira_id
            and produto_id = new.produto_id
            and tipo in ('ESTOQUE_BAIXO', 'PRATELEIRA_VAZIA')
            and resolvido = false;
      end if;
    end if;
  end if;

  return new;
end;
$$;

-- Optional low-storage mode: keep only the latest reading per shelf.
-- This disables historical readings for charts/reports.
create or replace function public.manter_apenas_ultima_leitura()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  delete from public.leituras
  where prateleira_id = new.prateleira_id
    and id <> new.id;
  return new;
end;
$$;

drop trigger if exists trg_manter_apenas_ultima_leitura on public.leituras;
create trigger trg_manter_apenas_ultima_leitura
after insert on public.leituras
for each row execute function public.manter_apenas_ultima_leitura();
