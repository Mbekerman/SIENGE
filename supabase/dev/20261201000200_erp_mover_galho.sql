-- bkm_dev, 01/dez/2026: mover galho (divisão muda de lugar no mesmo centro; com lançamento, recria no lugar novo e
-- desativa o antigo) (migration 20261201000100). Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo
-- é o da migration (as funções recriadas conferem antes que a versão no banco é a esperada). O script só se dá os papéis
-- donos das funções (sem herdar, só set) durante a transação e os tira antes do commit.
begin;
grant erp_conferencia, erp_acesso to current_user with inherit false, set true;

-- Mover galho (Moises, 28/11/2026: "Quero"; regras em 01/12/2026). Uma divisão (com os níveis abaixo dela) muda de
-- lugar na árvore do mesmo centro de custo, pelo pedido de acesso, com o poder de divisões (pedir, fazer direto, aprovar):
--   1. só dentro do mesmo centro;
--   2. indo para baixo de outro primeiro nível, passam a valer o acesso e a alçada do lugar novo: quem ganha acesso
--      com a mudança não aprova, e a tela mostra antes quem ganha e quem perde (erp.previa_mover);
--   3. o galho com lançamento (rateio, nota, título, previsão, orçamento, livro, pagamento ou alçada de título, nele
--      ou abaixo dele) não se move: o pedido "recriar no novo lugar" cria uma cópia (mesmos nomes e naturezas) no
--      destino e desativa o antigo, num pedido só. O histórico fica no antigo.
-- Travas: o nível de cima (ou o centro) não fica sem nenhum nível abaixo; não passa de 4 níveis; não vai para baixo dele
-- mesmo; o primeiro nível com acesso ou alçada próprios não desce sem tirá-los antes; nome repetido no destino é recusado.
-- O galho que perde o último filho não acontece (trava acima); o destino que era o último nível passa a ser a soma.
--
-- O pedido, a aplicação, os beneficiários e o gatilho das divisões são recriados inteiros, depois de conferir que a
-- versão no banco é a esperada (o mesmo texto vale no bkm_dev).

-- ---------------------------------------------------------------------------------------------
-- Ferramentas
-- ---------------------------------------------------------------------------------------------
-- Recria a função inteira como o dono dela, se a versão no banco for a esperada (sem comentários, espaços e quebras de
-- linha, que o editor do Supabase pode mudar).
create function pg_temp.recriar(p_fn regprocedure, p_esperado text, p_def text) returns void language plpgsql as $$
declare v_dono text; v_esq text; v_dar boolean;
begin
  if md5(regexp_replace(regexp_replace(pg_get_functiondef(p_fn), '--[^' || chr(10) || ']*', '', 'g'), '\s+', '', 'g')) <> p_esperado then
    raise exception '%: a versão no banco não é a esperada (falta migration anterior?); nada foi mudado', p_fn;
  end if;
  select pg_get_userbyid(p.proowner), n.nspname into v_dono, v_esq
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = p_fn;
  if v_dono = current_user then execute p_def; return; end if;
  v_dar := not has_schema_privilege(v_dono, v_esq, 'create');
  if v_dar then execute format('grant create on schema %I to %I', v_esq, v_dono); end if;
  execute format('set local role %I', v_dono);
  execute p_def;
  reset role;
  if v_dar then execute format('revoke create on schema %I from %I', v_esq, v_dono); end if;
end $$;
-- Passa a função nova para o dono (que recebe CREATE no esquema só durante a troca, se não tinha).
create function pg_temp.dono(p_fn regprocedure, p_dono text) returns void language plpgsql as $$
declare v_dar boolean := not has_schema_privilege(p_dono, 'erp', 'create');
begin
  if v_dar then execute format('grant create on schema erp to %I', p_dono); end if;
  execute format('alter function %s owner to %I', p_fn, p_dono);
  if v_dar then execute format('revoke create on schema erp from %I', p_dono); end if;
end $$;
-- O gatilho da auditoria é criado como erp_conferencia, com o direito de gatilho só durante a criação.
create function pg_temp.auditar(p_tabela text, p_chave text) returns void language plpgsql as $$
begin
  execute format('grant trigger on erp.%I to erp_conferencia', p_tabela);
  set local role erp_conferencia;
  execute format('create trigger %I after insert or update or delete on erp.%I for each row execute function erp.tg_auditoria(%L)',
                 't_aud_' || p_tabela, p_tabela, p_chave);
  reset role;
  execute format('revoke trigger on erp.%I from erp_conferencia', p_tabela);
end $$;


-- ---------------------------------------------------------------------------------------------
-- 1. O galho tem lançamento? (nele ou abaixo dele; só sim ou não)
-- ---------------------------------------------------------------------------------------------
create function erp._divisao_em_uso(p_divisao uuid) returns boolean language sql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
  with recursive g as (select id from erp.divisoes where id = p_divisao
                       union all select d.id from erp.divisoes d join g on d.mae_id = g.id),
       a as (select array_agg(id) ids from g)
  select exists (select 1 from erp.compromisso_rateios t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.documento_rateios t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.titulo_rateios t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.previsoes t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.orcamento_linhas t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.lancamentos t, a where t.divisao_id = any (a.ids) or t.subdivisao_id = any (a.ids))
      or exists (select 1 from erp.pagamentos t, a where t.divisao_id = any (a.ids))
      or exists (select 1 from erp.titulo_alcadas t, a where t.divisao_id = any (a.ids))
      or exists (select 1 from erp.previsao_alcadas t, a where t.divisao_id = any (a.ids))
      or exists (select 1 from erp.titulo_aprovacoes t, a where t.divisao_id = any (a.ids)) $$;

-- ---------------------------------------------------------------------------------------------
-- 2. As travas do mover (no pedido e de novo ao aplicar)
-- ---------------------------------------------------------------------------------------------
create function erp._validar_mover(d jsonb) returns void language plpgsql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare g erp.divisoes; v_dest erp.divisoes; v_destino uuid; v_recriar boolean; v_prof int; v_em_uso boolean;
begin
  select * into g from erp.divisoes where id = (d->>'id')::uuid;
  if g.id is null then raise exception 'Divisão não encontrada'; end if;
  if not g.ativa then raise exception 'Reative o nível antes de movê-lo'; end if;
  if d ? 'recriar' and jsonb_typeof(d->'recriar') <> 'boolean' then raise exception 'Diga se é para recriar no novo lugar'; end if;
  v_recriar := coalesce((d->>'recriar')::boolean, false);
  if d ? 'nome' and d->>'nome' is distinct from g.nome or d ? 'ativa' and (d->>'ativa')::boolean is distinct from g.ativa then
    raise exception 'Mover é um pedido só: renomeie ou desative em outro pedido';
  end if;
  if not d ? 'mae_id' then raise exception 'Diga para onde mover'; end if;
  v_destino := (d->>'mae_id')::uuid;
  if v_destino is not distinct from g.mae_id then raise exception 'O nível já está nesse lugar'; end if;
  if v_destino is not null then
    select * into v_dest from erp.divisoes where id = v_destino;
    if v_dest.id is null then raise exception 'Destino não encontrado'; end if;
    if v_dest.centro_custo_id <> g.centro_custo_id then raise exception 'Só se move dentro do mesmo centro de custo'; end if;
    if not v_dest.ativa then raise exception 'O destino está desativado'; end if;
    if exists (with recursive s as (select id from erp.divisoes where id = g.id
                                    union all select x.id from erp.divisoes x join s on x.mae_id = s.id)
               select 1 from s where id = v_destino) then
      raise exception 'Um nível não vai para baixo dele mesmo';
    end if;
  end if;
  -- não passa de 4 níveis (o galho inteiro vai junto)
  with recursive s as (select id, nivel from erp.divisoes where id = g.id
                       union all select x.id, x.nivel from erp.divisoes x join s on x.mae_id = s.id)
  select max(nivel) - g.nivel into v_prof from s;
  if coalesce(v_dest.nivel, 0) + 1 + v_prof > 4 then
    raise exception 'Não cabe: o galho passaria de 4 níveis abaixo do centro de custo';
  end if;
  if exists (select 1 from erp.divisoes x where x.centro_custo_id = g.centro_custo_id and x.mae_id is not distinct from v_destino
              and x.id <> g.id and lower(x.nome) = lower(g.nome)) then
    raise exception 'Já existe um nível com este nome no destino';
  end if;
  -- o lugar de onde sai não fica sem nenhum nível abaixo (ficaria sem lista de naturezas)
  if not exists (select 1 from erp.divisoes x where x.centro_custo_id = g.centro_custo_id and x.mae_id is not distinct from g.mae_id
                  and x.ativa and x.id <> g.id) then
    raise exception '%', case when g.mae_id is null then 'O centro ficaria sem nenhuma divisão: crie antes outra divisão nele'
                              else 'O nível de cima ficaria sem nenhum nível abaixo: crie antes outro nível nele' end;
  end if;
  v_em_uso := erp._divisao_em_uso(g.id);
  if v_em_uso and not v_recriar then
    raise exception 'O nível tem lançamentos e não se move: peça para recriar no novo lugar (o antigo é desativado)';
  elsif not v_em_uso and v_recriar then
    raise exception 'O nível não tem lançamentos: mova em vez de recriar';
  end if;
  -- o primeiro nível com acesso ou alçada próprios não desce sem tirá-los (lá só vale o primeiro nível)
  if not v_recriar and g.mae_id is null and v_destino is not null
     and (exists (select 1 from erp.perfil_centro_divisoes where divisao_id = g.id)
          or exists (select 1 from erp.excecoes_divisao where divisao_id = g.id)
          or exists (select 1 from erp.alcadas_pagamento where divisao_id = g.id)) then
    raise exception 'O nível tem acesso ou alçada próprios: tire-os antes de pô-lo abaixo de outro';
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. Mover (ou recriar no novo lugar); só pela aplicação do pedido
-- ---------------------------------------------------------------------------------------------
create function erp._copiar_galho(p_origem uuid, p_mae uuid, p_centro uuid) returns uuid language plpgsql as $$
declare v_novo uuid := gen_random_uuid(); f record;
begin
  insert into erp.divisoes (id, centro_custo_id, mae_id, nome) select v_novo, p_centro, p_mae, nome from erp.divisoes where id = p_origem;
  if exists (select 1 from erp.divisoes where mae_id = p_origem and ativa) then
    for f in select id from erp.divisoes where mae_id = p_origem and ativa order by nome loop
      perform erp._copiar_galho(f.id, v_novo, p_centro);
    end loop;
  else
    insert into erp.naturezas_liberadas (centro_custo_id, divisao_id, natureza_id)
    select p_centro, v_novo, l.natureza_id from erp.naturezas_liberadas l join erp.naturezas n on n.id = l.natureza_id
     where l.centro_custo_id = p_centro and l.divisao_id = p_origem and n.ativa and erp.natureza_folha(n.id);
  end if;
  return v_novo;
end $$;

create function erp._mover_divisao(d jsonb) returns void language plpgsql as $$
declare g erp.divisoes; v_destino uuid := (d->>'mae_id')::uuid; f record;
begin
  if not erp.agindo_como('erp_acesso') then raise exception 'Só pelo pedido aprovado'; end if;
  select * into g from erp.divisoes where id = (d->>'id')::uuid;
  if coalesce((d->>'recriar')::boolean, false) then
    perform erp._copiar_galho(g.id, v_destino, g.centro_custo_id);
    for f in with recursive s as (select id, nivel from erp.divisoes where id = g.id
                                  union all select x.id, x.nivel from erp.divisoes x join s on x.mae_id = s.id)
             select s.id from s join erp.divisoes x on x.id = s.id where x.ativa order by s.nivel desc loop
      update erp.divisoes set ativa = false where id = f.id;
    end loop;
  else
    update erp.divisoes set mae_id = v_destino where id = g.id;
    for f in with recursive s as (select id, nivel from erp.divisoes where mae_id = g.id
                                  union all select x.id, x.nivel from erp.divisoes x join s on x.mae_id = s.id)
             select id from s order by nivel loop
      update erp.divisoes set nivel = nivel where id = f.id;         -- o gatilho refaz nível e raiz pelo de cima
    end loop;
  end if;
  -- o destino deixa de ter lista própria: vale a soma das de baixo
  delete from erp.naturezas_liberadas where centro_custo_id = g.centro_custo_id and divisao_id is not distinct from v_destino;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. A prévia: tem lançamento? quem ganha e quem perde acesso com a mudança
-- ---------------------------------------------------------------------------------------------
create function erp.previa_mover(p_divisao uuid, p_destino uuid) returns jsonb language plpgsql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare g erp.divisoes; v_antes uuid[]; v_depois uuid[]; v_raiz uuid; v_em_uso boolean;
begin
  if not (erp.sou_master() or erp.tem_poder('divisoes', 'pedir') or erp.tem_poder('divisoes', 'aprovar')) then
    raise exception 'Você não tem poder sobre divisões';
  end if;
  select * into g from erp.divisoes where id = p_divisao;
  if g.id is null then raise exception 'Divisão não encontrada'; end if;
  -- S-149: o destino é conferido como no pedido (existe, mesmo centro, ativo), para a prévia não mostrar outro centro
  if p_destino is not null and not exists (select 1 from erp.divisoes where id = p_destino) then raise exception 'Destino não encontrado'; end if;
  if p_destino is not null and not exists (select 1 from erp.divisoes where id = p_destino and centro_custo_id = g.centro_custo_id) then
    raise exception 'Só se move dentro do mesmo centro de custo';
  end if;
  if p_destino is not null and not exists (select 1 from erp.divisoes where id = p_destino and ativa) then raise exception 'O destino está desativado'; end if;
  v_em_uso := erp._divisao_em_uso(g.id);
  -- quem tem o primeiro nível de antes e o de depois (pelo modelo ou por exceção da divisão)
  select array_agg(distinct u) into v_antes from (
    select a.user_id u from erp.atribuicoes a where (a.fim is null or a.fim >= current_date)
       and erp._nivel_modelo(a.perfil_id, g.centro_custo_id, coalesce(g.raiz_id, g.id)) is not null
    union select x.user_id from erp.excecoes_divisao x where x.divisao_id = coalesce(g.raiz_id, g.id) and x.nivel <> 'nenhum'
                                                     and (x.fim is null or x.fim >= current_date)) q;
  if p_destino is null and not v_em_uso then v_raiz := g.id;                       -- vira primeiro nível (ele mesmo)
  elsif p_destino is not null then select coalesce(raiz_id, id) into v_raiz from erp.divisoes where id = p_destino;
  end if;
  if v_raiz is not null then
    select array_agg(distinct u) into v_depois from (
      select a.user_id u from erp.atribuicoes a where (a.fim is null or a.fim >= current_date)
         and erp._nivel_modelo(a.perfil_id, g.centro_custo_id, v_raiz) is not null
      union select x.user_id from erp.excecoes_divisao x where x.divisao_id = v_raiz and x.nivel <> 'nenhum'
                                                       and (x.fim is null or x.fim >= current_date)) q;
  else
    -- recriado como primeiro nível novo: quem tem todas as divisões ou as futuras do centro
    select array_agg(distinct a.user_id) into v_depois from erp.atribuicoes a join erp.perfil_centros pc on pc.perfil_id = a.perfil_id
     where pc.centro_custo_id = g.centro_custo_id and (pc.divisoes = 'todas' or pc.divisoes_futuras)
       and (a.fim is null or a.fim >= current_date);
  end if;
  return jsonb_build_object('em_uso', v_em_uso,
    'ganham', coalesce((select jsonb_agg(u.nome order by u.nome) from erp.usuarios u
                         where u.id = any (coalesce(v_depois, '{}')) and not u.id = any (coalesce(v_antes, '{}')) and u.ativo), '[]'),
    'perdem', coalesce((select jsonb_agg(u.nome order by u.nome) from erp.usuarios u
                         where u.id = any (coalesce(v_antes, '{}')) and not u.id = any (coalesce(v_depois, '{}')) and u.ativo), '[]'));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. O gatilho das divisões, os beneficiários, o pedido e a aplicação (recriados inteiros)
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.tg_divisao()', '38e071369146658d38d36d94d5aa9a72', $f$
create or replace function erp.tg_divisao() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE', 'TRUNCATE') then raise exception 'Divisão não se apaga; desative'; end if;
  if not (erp.agindo_como('erp_acesso') or erp.sistema()) then
    raise exception 'Divisão só se cria, renomeia ou desativa por pedido aprovado (erp.pedir_mudanca_acesso)';
  end if;
  if tg_op = 'INSERT' then
    new.criado_em := clock_timestamp();
    if new.mae_id is null then
      new.raiz_id := new.id; new.nivel := 1;
    else
      select coalesce(m.raiz_id, m.id), m.nivel + 1 into new.raiz_id, new.nivel from erp.divisoes m where m.id = new.mae_id;
      if new.nivel > 4 then raise exception 'A divisão vai até 4 níveis abaixo do centro de custo'; end if;
      if not (select ativa from erp.divisoes where id = new.mae_id) then raise exception 'O nível de cima está desativado'; end if;
    end if;
    return new;
  end if;
  if new.centro_custo_id <> old.centro_custo_id or new.criado_em <> old.criado_em then
    raise exception 'A divisão não muda de centro de custo, de nível de cima nem de data de criação';
  end if;
  if erp.agindo_como('erp_acesso') then
    -- o pedido aprovado (mover galho, Moises, 01/12/2026): o nível e a raiz sempre saem do nível de cima
    if new.mae_id is null then
      new.raiz_id := new.id; new.nivel := 1;
    else
      select coalesce(m.raiz_id, m.id), m.nivel + 1 into new.raiz_id, new.nivel from erp.divisoes m where m.id = new.mae_id;
      if new.nivel > 4 then raise exception 'A divisão vai até 4 níveis abaixo do centro de custo'; end if;
      if new.mae_id is distinct from old.mae_id then
        -- defesa em profundidade (S-149): o destino é do mesmo centro, está ativo e não fecha ciclo
        if not exists (select 1 from erp.divisoes m where m.id = new.mae_id and m.centro_custo_id = new.centro_custo_id and m.ativa) then
          raise exception 'O nível de cima precisa ser do mesmo centro de custo e estar ativo';
        end if;
        if exists (with recursive acima(id, mae_id, n) as (
                     select id, mae_id, 1 from erp.divisoes where id = new.mae_id
                     union all select d.id, d.mae_id, acima.n + 1 from erp.divisoes d join acima on d.id = acima.mae_id where acima.n < 10)
                   select 1 from acima where id = new.id) then
          raise exception 'Um nível não vai para baixo dele mesmo';
        end if;
      end if;
    end if;
  elsif new.mae_id is distinct from old.mae_id or new.raiz_id is distinct from old.raiz_id or new.nivel <> old.nivel then
    raise exception 'A divisão não muda de centro de custo, de nível de cima nem de data de criação';
  end if;
  if old.ativa and not new.ativa and exists (select 1 from erp.divisoes where mae_id = new.id and ativa) then
    raise exception 'Desative antes os subníveis desta divisão';
  elsif new.ativa and not old.ativa and new.mae_id is not null and not (select ativa from erp.divisoes where id = new.mae_id) then
    raise exception 'O nível de cima está desativado';
  end if;
  return new;
end $$;
$f$);
select pg_temp.recriar('erp._beneficiarios_acesso(text, jsonb, jsonb)', '8d2e3ff97488d9a381fef3e260b572b8', $f$

create or replace function erp._beneficiarios_acesso(p_tabela text, d jsonb, a jsonb) returns uuid[] language plpgsql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_centro uuid;
begin
  if p_tabela in ('atribuicoes','excecoes_centro','excecoes_divisao','excecoes_natureza','centro_diretores','centro_aprovadores','listas_financeiro','aprovadores_acesso') then
    return array_remove(array[(d->>'user_id')::uuid, (a->>'user_id')::uuid], null);
  elsif p_tabela = 'usuarios' then
    return array[(d->>'id')::uuid];
  elsif p_tabela in ('atribuicao_tipos','atribuicao_nucleos') then
    return array(select user_id from erp.atribuicoes where id = (d->>'atribuicao_id')::uuid
                 union select (m.dados->>'user_id')::uuid from erp.mudancas_acesso m
                        where m.tabela = 'atribuicoes' and m.dados->>'id' = d->>'atribuicao_id' and m.situacao = 'pendente');
  elsif p_tabela in ('perfis_modelo','perfil_centros','perfil_centro_divisoes','perfil_naturezas') then
    return array(select distinct user_id from erp.atribuicoes where perfil_id = coalesce(d->>'perfil_id', d->>'id')::uuid);
  elsif p_tabela = 'naturezas' then
    return array(select user_id from erp.atribuicoes union select user_id from erp.excecoes_centro where nivel <> 'nenhum'
                 union select user_id from erp.excecoes_divisao where nivel <> 'nenhum');
  elsif p_tabela = 'divisoes' then
    return array(select a2.user_id from erp.atribuicoes a2 join erp.perfil_centros pc on pc.perfil_id = a2.perfil_id
                  where pc.centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid
                 union select user_id from erp.excecoes_centro
                        where centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid and nivel <> 'nenhum'
                 -- mover galho (Moises, 01/12/2026): também quem tem a divisão de primeiro nível do destino por exceção
                 union select x.user_id from erp.excecoes_divisao x
                        where a is not null and d->'mae_id' is distinct from a->'mae_id' and x.nivel <> 'nenhum'
                          and x.divisao_id = case when d->>'mae_id' is null then (d->>'id')::uuid
                                                  else (select coalesce(dv.raiz_id, dv.id) from erp.divisoes dv where dv.id = (d->>'mae_id')::uuid) end);
  elsif p_tabela in ('nucleo_centros', 'centros_custo') then
    -- ligar o centro num núcleo, e renomear, desativar ou reativar o centro: quem tem acesso ao centro (o centro novo
    -- ainda não tem ninguém)
    v_centro := case when p_tabela = 'centros_custo' then coalesce(d->>'id', a->>'id')
                     else coalesce(d->>'centro_custo_id', a->>'centro_custo_id') end::uuid;
    return array(select a2.user_id from erp.atribuicoes a2 join erp.perfil_centros pc on pc.perfil_id = a2.perfil_id
                  where pc.centro_custo_id = v_centro
                 union select user_id from erp.excecoes_centro where centro_custo_id = v_centro and nivel <> 'nenhum'
                 union select x.user_id from erp.excecoes_divisao x join erp.divisoes dv on dv.id = x.divisao_id
                        where dv.centro_custo_id = v_centro and x.nivel <> 'nenhum'
                 union select user_id from erp.centro_aprovadores where centro_custo_id = v_centro
                 union select user_id from erp.centro_diretores where centro_custo_id = v_centro);
  elsif p_tabela = 'nucleos_economicos' then
    return array(select a2.user_id from erp.atribuicoes a2 join erp.atribuicao_tipos t on t.atribuicao_id = a2.id
                  where t.tipo_nucleo = d->>'tipo');
  end if;
  return '{}';
end $$;
$f$);
select pg_temp.recriar('erp.pedir_mudanca_acesso(text, text, jsonb, text)', '8ad8448f5b5b6cd54552a42e147248bc', $f$

create or replace function erp.pedir_mudanca_acesso(p_tabela text, p_operacao text, p_dados jsonb, p_motivo text) returns uuid
  language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_eu uuid := erp.eu(); v_antes jsonb; v_dados jsonb := p_dados; v_benef uuid[] := '{}'; v_min int;
        v_id uuid; v_aprov int; v_tipo text; v_tp text := erp._tipo_poder(p_tabela); v_master boolean := erp.sou_master();
        v_falta boolean := false; v_motivo text := nullif(trim(coalesce(p_motivo, '')), ''); v_centro uuid;
begin
  if v_eu is null then raise exception 'O pedido precisa de um usuário'; end if;
  if p_operacao not in ('incluir','alterar','excluir') then raise exception 'Operação inválida: %', p_operacao; end if;
  -- quem pede: nos tipos de poder, quem tem o poder de pedir (ou de fazer direto) no tipo (Moises, 28/11/2026); nos
  -- outros, o administrador. Dentro desta definer a marca erp_acesso vale; o poder e o administrador são conferidos
  -- pelo cadastro.
  if v_tp is not null then
    if not erp._poder_de(v_eu, v_tp, 'pedir') then
      raise exception 'Você não tem poder para pedir mudanças em %', (select lower(rotulo) from erp.regras_poder where tipo = v_tp);
    end if;
  elsif not coalesce((erp.meu_usuario()).administrador, false) and not v_master then
    raise exception 'Só o administrador pode mudar a configuração';
  end if;
  if v_tp is null and not exists (select 1 from erp.regras_mudanca_acesso where tabela = p_tabela)
     and p_tabela not in ('usuarios','centro_aprovadores','centro_diretores','listas_financeiro') then
    raise exception 'A tabela % não é de acesso', p_tabela;
  end if;
  if p_tabela in ('naturezas','nucleos_economicos','regra_acesso','usuarios') and p_operacao <> 'alterar' then
    raise exception 'Em % o pedido só altera', p_tabela;
  end if;
  if v_tp is not null and v_dados ? 'nome' then
    if jsonb_typeof(v_dados->'nome') is distinct from 'string' then raise exception 'Diga o nome'; end if;
    v_dados := jsonb_set(v_dados, '{nome}', to_jsonb(trim(v_dados->>'nome')));
  end if;

  -- centro de custo (o tronco): cria com nome e naturezas; renomeia, desativa e reativa
  if p_tabela = 'centros_custo' then
    if p_operacao = 'excluir' then raise exception 'Centro de custo não se apaga; desative'; end if;
    if exists (select 1 from jsonb_object_keys(v_dados) k
                where k not in ('id','nome','ativo') and not (p_operacao = 'incluir' and k = 'naturezas')) then
      raise exception 'O pedido de centro de custo só cria (nome e naturezas), renomeia, desativa e reativa';
    end if;
    if p_operacao = 'incluir' then
      if not v_dados ? 'nome' then raise exception 'Diga o nome do centro de custo'; end if;
      if v_dados ? 'ativo' and not (v_dados->>'ativo')::boolean then raise exception 'O centro novo nasce ativo'; end if;
      v_dados := jsonb_set(v_dados, '{naturezas}', to_jsonb(erp._naturezas_marcadas(coalesce(v_dados->'naturezas', '[]'))));
      if jsonb_array_length(v_dados->'naturezas') = 0 then
        raise exception 'Marque as naturezas liberadas para lançamento no centro novo';
      end if;
    end if;
    if v_dados ? 'nome' then
      if length(v_dados->>'nome') = 0 then raise exception 'Diga o nome do centro de custo'; end if;
      if length(v_dados->>'nome') > 60 then raise exception 'O nome do centro de custo tem até 60 caracteres'; end if;
      if exists (select 1 from erp.centros_custo where lower(nome) = lower(v_dados->>'nome') and id::text is distinct from v_dados->>'id')
         or exists (select 1 from erp.mudancas_acesso m where m.tabela = 'centros_custo' and m.situacao = 'pendente'
                     and lower(m.dados->>'nome') = lower(v_dados->>'nome')) then
        raise exception 'Já existe (ou já foi pedido) um centro de custo com este nome';
      end if;
    end if;
  end if;

  if p_tabela = 'divisoes' and p_operacao = 'excluir' then raise exception 'Divisão não se apaga; desative'; end if;
  if p_tabela = 'divisoes' and exists (select 1 from jsonb_object_keys(v_dados) k
                                        where k not in ('id','nome','ativa') and not (p_operacao = 'incluir' and k in ('centro_custo_id','mae_id','naturezas','copiar_de'))
                                          and not (p_operacao = 'alterar' and k in ('mae_id','recriar'))) then
    raise exception 'O pedido de divisão só cria (centro, nível de cima, nome e naturezas), renomeia, desativa e move';
  end if;
  if p_tabela = 'divisoes' and v_dados ? 'nome' then
    if length(v_dados->>'nome') = 0 then raise exception 'Diga o nome da divisão'; end if;
    if length(v_dados->>'nome') > 60 then raise exception 'O nome da divisão tem até 60 caracteres'; end if;
  end if;
  -- as naturezas fazem parte da criação de cada nível (Moises, 15/11/2026): a lista marcada (à
  -- mão ou por modelo salvo) ou a cópia da lista de uma irmã; o primeiro nível abaixo de quem
  -- ainda tem lista pode copiar a dele (ele passa a ser a soma das de baixo)
  if p_tabela = 'divisoes' and p_operacao = 'incluir' then
    if not v_dados ? 'nome' then raise exception 'Diga o nome da divisão'; end if;
    if v_dados ? 'copiar_de' then
      if v_dados ? 'naturezas' then
        raise exception 'Diga a lista de naturezas ou de quem copiar, não os dois';
      end if;
      perform erp._origem_naturezas(v_dados);
    else
      if jsonb_typeof(v_dados->'naturezas') is distinct from 'array' or jsonb_array_length(v_dados->'naturezas') = 0 then
        raise exception 'Diga as naturezas liberadas para lançamento no nível novo (marcadas, por modelo ou copiadas de uma irmã)';
      end if;
      v_dados := jsonb_set(v_dados, '{naturezas}', to_jsonb(erp._naturezas_marcadas(v_dados->'naturezas')));
    end if;
    -- o mesmo nome no mesmo nível de cima já existe ou já foi pedido
    v_centro := coalesce((select x.centro_custo_id from erp.divisoes x where x.id = (v_dados->>'mae_id')::uuid),
                         (v_dados->>'centro_custo_id')::uuid);
    if exists (select 1 from erp.divisoes d where d.centro_custo_id = v_centro
                  and d.mae_id is not distinct from (v_dados->>'mae_id')::uuid and lower(d.nome) = lower(v_dados->>'nome'))
       or exists (select 1 from erp.mudancas_acesso m where m.tabela = 'divisoes' and m.situacao = 'pendente' and m.operacao = 'incluir'
                     and m.dados->>'mae_id' is not distinct from v_dados->>'mae_id'
                     and (v_dados ? 'mae_id' or m.dados->>'centro_custo_id' = v_dados->>'centro_custo_id')
                     and lower(m.dados->>'nome') = lower(v_dados->>'nome')) then
      raise exception 'Já existe (ou já foi pedida) uma divisão com este nome no mesmo lugar';
    end if;
  end if;
  if p_tabela = 'nucleo_centros' then
    if p_operacao = 'excluir' then raise exception 'O vínculo do centro com o núcleo não se apaga; desligue'; end if;
    if exists (select 1 from jsonb_object_keys(v_dados) k where k not in ('nucleo_economico_id','centro_custo_id','ligado')) then
      raise exception 'O pedido de centro no núcleo só leva o núcleo, o centro e ligado';
    end if;
    if (v_dados->>'ligado')::boolean is not true then
      raise exception 'O pedido só liga o centro no núcleo; desligar é direto';
    end if;
    if not exists (select 1 from erp.nucleos_economicos where id = (v_dados->>'nucleo_economico_id')::uuid and ativo) then
      raise exception 'Núcleo não encontrado (ou desativado)';
    end if;
    if not exists (select 1 from erp.centros_custo where id = (v_dados->>'centro_custo_id')::uuid and ativo) then
      raise exception 'Centro de custo não encontrado (ou desativado)';
    end if;
    if exists (select 1 from erp.nucleo_centros where nucleo_economico_id = (v_dados->>'nucleo_economico_id')::uuid
                and centro_custo_id = (v_dados->>'centro_custo_id')::uuid and ligado) then
      raise exception 'O centro já está ligado neste núcleo';
    end if;
    if exists (select 1 from erp.mudancas_acesso m where m.tabela = 'nucleo_centros' and m.situacao = 'pendente'
                and m.dados->>'nucleo_economico_id' = v_dados->>'nucleo_economico_id'
                and m.dados->>'centro_custo_id' = v_dados->>'centro_custo_id') then
      raise exception 'Já há um pedido pendente para ligar este centro neste núcleo';
    end if;
  end if;
  -- um pedido pendente por vez para mudar o mesmo centro ou a mesma divisão
  if p_tabela in ('centros_custo','divisoes') and p_operacao = 'alterar'
     and exists (select 1 from erp.mudancas_acesso m where m.tabela = p_tabela and m.situacao = 'pendente'
                  and m.operacao = 'alterar' and m.dados->>'id' = v_dados->>'id') then
    raise exception 'Já há um pedido pendente para mudar este %', case p_tabela when 'divisoes' then 'nível' else 'centro de custo' end;
  end if;
  if p_tabela = 'usuarios' and exists (select 1 from jsonb_object_keys(v_dados) k where k not in ('id','papel','contador','ativo')) then
    raise exception 'O pedido de usuário só muda o papel e o contador e ativa o usuário novo (login, desativar e marca de sucessor: só o master)';
  end if;
  if p_tabela = 'usuarios' and v_dados ? 'ativo' and not (
       coalesce((v_dados->>'ativo')::boolean, false)
       and exists (select 1 from erp.usuarios where id = (v_dados->>'id')::uuid and not ativo and ativado_em is null)) then
    raise exception 'Pelo pedido, só se ativa o usuário novo (nunca ativado); desativar e reativar: só o master';
  end if;
  if p_tabela = 'usuarios' and exists (select 1 from erp.usuarios where id = (v_dados->>'id')::uuid and administrador)
     and (coalesce(v_dados->>'papel', 'leitura') not in ('analista','leitura') or coalesce((v_dados->>'contador')::boolean, false)) then
    raise exception 'Administrador não aprova nada no ERP: só papel analista ou leitura, sem contador';
  end if;
  if p_tabela = 'naturezas' and exists (select 1 from jsonb_object_keys(v_dados) k where k not in ('id','restrita','mae_id')) then
    raise exception 'O pedido de natureza só muda a marca restrita e o galho';
  end if;
  if p_tabela = 'nucleos_economicos' and exists (select 1 from jsonb_object_keys(v_dados) k where k not in ('id','tipo')) then
    raise exception 'O pedido de núcleo só muda o tipo';
  end if;
  -- chaves geradas no pedido, para o pedido de uma atribuição nova já poder levar núcleos e tipos
  if p_operacao = 'incluir' and p_tabela in ('perfis_modelo','atribuicoes','excecoes_natureza','divisoes','centros_custo') and not (v_dados ? 'id') then
    v_dados := v_dados || jsonb_build_object('id', gen_random_uuid());
  end if;
  v_antes := erp._linha_acesso(p_tabela, v_dados);
  if p_operacao = 'incluir' and v_antes is not null then raise exception 'Já existe: altere em vez de incluir'; end if;
  if p_operacao <> 'incluir' and v_antes is null then raise exception 'Não existe o registro a %', p_operacao; end if;
  if p_operacao = 'alterar' then
    v_dados := v_antes || v_dados;
    if v_tp is not null and v_dados = v_antes then raise exception 'Nada a mudar'; end if;
    -- mover galho (Moises, 01/12/2026): só no mesmo centro; com lançamento não move, recria no lugar novo
    if p_tabela = 'divisoes' and (v_dados->'mae_id' is distinct from v_antes->'mae_id' or v_dados ? 'recriar') then
      perform erp._validar_mover(v_dados);
    end if;
  end if;

  v_benef := erp._beneficiarios_acesso(p_tabela, v_dados, v_antes);

  -- quem aprova
  if v_master then
    v_tipo := 'nenhuma';                                     -- o master faz qualquer mudança na hora
  elsif v_tp is not null then
    -- poder de configuração (Moises, 28/11/2026): quem faz direto, na hora (o master é avisado); os outros, pela lista
    -- de quem tem o poder de aprovar no tipo, no mínimo do tipo; sem aprovadores bastantes, o master
    -- quem ganha acesso com a mudança não faz direto: vai à aprovação como os outros (S-147)
    if erp._poder_de(v_eu, v_tp, 'direto') and v_eu <> all (coalesce(v_benef, '{}')) then
      v_tipo := 'direto';
    else
      select minimo into v_min from erp.regras_poder where tipo = v_tp;
      select count(*) into v_aprov from erp.poderes_config p
       where p.tipo = v_tp and p.aprovar and p.user_id <> v_eu and p.user_id <> all (v_benef)
         and erp._poder_de(p.user_id, v_tp, 'aprovar')
         and not exists (select 1 from erp.master mm where mm.user_id = p.user_id);
      if v_aprov >= v_min then v_tipo := 'poder';
      else v_tipo := 'master'; v_min := 1; v_falta := true; end if;
    end if;
  elsif p_tabela = 'listas_financeiro' then
    v_tipo := 'master';                                      -- AF, AO e AD (Moises, 14/11/2026), nunca dispensado
  elsif p_tabela in ('aprovadores_acesso','regra_acesso') then
    v_tipo := 'unanime';
  elsif p_tabela = 'centro_aprovadores' then
    v_tipo := erp._nivel_aprovacao('gestor_area');
  elsif p_tabela = 'centro_diretores' then
    v_tipo := erp._nivel_aprovacao('diretor_area');
  elsif p_tabela = 'usuarios' then
    v_tipo := 'nenhuma';
    if not (v_antes->>'ativo')::boolean and (v_dados->>'ativo')::boolean then
      v_tipo := erp._maior_aprovacao(v_tipo, erp._nivel_aprovacao(v_antes->>'papel'));
    end if;
    if v_dados->>'papel' <> v_antes->>'papel' then
      v_tipo := erp._maior_aprovacao(v_tipo, erp._maior_aprovacao(erp._nivel_aprovacao(v_antes->>'papel'), erp._nivel_aprovacao(v_dados->>'papel')));
    end if;
    if v_dados->>'contador' <> v_antes->>'contador' then
      v_tipo := erp._maior_aprovacao(v_tipo, erp._nivel_aprovacao('contador'));
    end if;
  elsif (select exige_aprovacao from erp.regras_mudanca_acesso where tabela = p_tabela) then
    v_tipo := 'lista';                                       -- o mínimo da regra_acesso
  else
    v_tipo := 'nenhuma';                                     -- o master dispensou
  end if;

  -- nos níveis, "lista" é todos da lista (E) e "delegado" é um dos delegados (OU) (Moises, 14/11/2026)
  if p_tabela in ('usuarios','centro_aprovadores','centro_diretores') and v_tipo = 'lista' then v_tipo := 'unanime'; end if;
  if v_tipo in ('nenhuma','direto') then
    insert into erp.mudancas_acesso (tabela, operacao, dados, antes, beneficiarios, motivo, pedida_por, minimo, aprovacao, tipo_poder)
    values (p_tabela, p_operacao, v_dados, v_antes, v_benef,
            coalesce(v_motivo, case when v_tipo = 'direto' then 'Feito direto, com o poder dado pelo master' end),
            v_eu, 0, v_tipo, v_tp) returning id into v_id;
    perform erp._aplicar_mudanca_acesso(v_id);
    return v_id;
  end if;
  if v_tp is not null and v_motivo is null then raise exception 'Diga o motivo do pedido'; end if;
  if v_tp is not null then
    null;                                                    -- o mínimo já está dito acima
  elsif v_tipo = 'master' then
    if (select user_id from erp.master) = any (v_benef) then
      raise exception 'O master ganha acesso com a mudança: ele mesmo a faz';
    end if;
    v_min := 1;
  elsif v_tipo = 'delegado' then
    select count(*) into v_aprov from erp.delegados_acesso a join erp.usuarios u on u.id = a.user_id and u.ativo and not u.so_sucessao
     where a.user_id <> v_eu and a.user_id <> all (v_benef);
    if v_aprov = 0 and (select user_id from erp.master) = any (v_benef) then
      raise exception 'Não há delegado que possa aprovar esta mudança';
    end if;
    v_min := 1;
  else
    select count(*) into v_aprov from erp.aprovadores_acesso a join erp.usuarios u on u.id = a.user_id and u.ativo
     where a.user_id <> v_eu and a.user_id <> all (v_benef);
    if v_tipo = 'unanime' then
      v_min := v_aprov;                                       -- unanimidade de quem pode aprovar
      if v_min = 0 then raise exception 'Sem outro aprovador na lista, só o master muda a lista'; end if;
    else
      select minimo into v_min from erp.regra_acesso;
    end if;
    if v_aprov < v_min then
      raise exception 'Não há aprovadores de acesso suficientes para esta mudança (precisa de %, há %)', v_min, v_aprov;
    end if;
  end if;
  insert into erp.mudancas_acesso (tabela, operacao, dados, antes, beneficiarios, motivo, pedida_por, minimo, aprovacao, tipo_poder)
  values (p_tabela, p_operacao, v_dados, v_antes, v_benef, coalesce(v_motivo, p_motivo), v_eu, v_min, v_tipo, v_tp) returning id into v_id;
  -- o pedido de poder avisa quem pode aprová-lo (ou o master, quando faltam aprovadores)
  if v_tp is not null then
    perform erp.registrar_evento('poder_pedido', p_tabela, v_id::text, null, null,
      jsonb_build_object('mudanca_id', v_id, 'tipo_poder', v_tp, 'operacao', p_operacao, 'dados', v_dados, 'antes', v_antes,
                         'motivo', v_motivo, 'aprovacao', v_tipo, 'minimo', v_min, 'beneficiarios', to_jsonb(v_benef))
      || case when v_falta then jsonb_build_object('falta_aprovadores', true, 'aprovadores_disponiveis', v_aprov) else '{}' end);
  end if;
  return v_id;
end $$;
$f$);
select pg_temp.recriar('erp._aplicar_mudanca_acesso(uuid)', '7aac04d61d1f8d8e7d322b3e81280057', $f$

create or replace function erp._aplicar_mudanca_acesso(p_id uuid) returns void language plpgsql
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare m erp.mudancas_acesso; d jsonb; v_obs boolean := false; v_nat uuid[]; v_centro uuid;
begin
  select * into m from erp.mudancas_acesso where id = p_id for update;
  d := m.dados;
  if m.operacao <> 'incluir' and erp._linha_acesso(m.tabela, d) is distinct from m.antes then
    v_obs := true;
  end if;
  -- pedido de poder que esperou aprovação: o que valia no pedido precisa valer agora (corrida entre pedidos)
  if not v_obs and m.tipo_poder is not null and m.aprovacao in ('poder','master') then
    -- quem pediu perdeu o poder de pedir (ou foi desativado)
    if not erp._poder_de(m.pedida_por, m.tipo_poder, 'pedir') then v_obs := true; end if;
    if m.tabela = 'centros_custo' and d ? 'nome'
       and exists (select 1 from erp.centros_custo where lower(nome) = lower(d->>'nome') and id::text <> d->>'id') then
      v_obs := true;                                         -- outro centro ficou com o nome
    end if;
    if m.tabela = 'divisoes' and m.operacao = 'incluir' then
      v_centro := coalesce((d->>'centro_custo_id')::uuid, (select centro_custo_id from erp.divisoes where id = (d->>'mae_id')::uuid));
      if exists (select 1 from erp.divisoes x where x.centro_custo_id = v_centro and x.mae_id is not distinct from (d->>'mae_id')::uuid
                  and lower(x.nome) = lower(d->>'nome'))
         or not exists (select 1 from erp.centros_custo where id = v_centro and ativo) then
        v_obs := true;                                       -- o nome foi tomado, ou o centro foi desativado
      end if;
    end if;
    if m.tabela = 'nucleo_centros'
       and (not exists (select 1 from erp.nucleos_economicos where id = (d->>'nucleo_economico_id')::uuid and ativo)
            or not exists (select 1 from erp.centros_custo where id = (d->>'centro_custo_id')::uuid and ativo)) then
      v_obs := true;                                         -- núcleo ou centro desativado enquanto esperava
    end if;
  end if;
  if m.tabela = 'nucleo_centros' and m.operacao = 'incluir' and erp._linha_acesso('nucleo_centros', d) is not null then
    v_obs := true;                                           -- outro pedido já ligou
  end if;
  if m.tabela = 'centros_custo' and m.operacao = 'incluir'
     and exists (select 1 from erp.centros_custo where lower(nome) = lower(d->>'nome')) then
    v_obs := true;
  end if;
  if v_obs then
    update erp.mudancas_acesso set situacao = 'obsoleta', encerrada_em = clock_timestamp() where id = p_id;
    perform erp._evento_poder(p_id);
    return;
  end if;
  case m.tabela
  when 'perfis_modelo' then
    if m.operacao = 'incluir' then insert into erp.perfis_modelo select * from jsonb_populate_record(null::erp.perfis_modelo, d || jsonb_build_object('ativo', coalesce((d->>'ativo')::boolean, true)));
    elsif m.operacao = 'alterar' then update erp.perfis_modelo t set nome = r.nome, descricao = r.descricao, ativo = r.ativo from jsonb_populate_record(null::erp.perfis_modelo, d) r where t.id = r.id;
    else delete from erp.perfis_modelo where id = (d->>'id')::uuid; end if;
  when 'perfil_centros' then
    -- a data de criação é sempre a de quando vale (é o corte das divisões futuras)
    if m.operacao = 'incluir' then
      insert into erp.perfil_centros (perfil_id, centro_custo_id, nivel, divisoes, divisoes_futuras)
      select r.perfil_id, r.centro_custo_id, r.nivel, coalesce(r.divisoes, 'todas'), coalesce(r.divisoes_futuras, false)
        from jsonb_populate_record(null::erp.perfil_centros, d) r;
    elsif m.operacao = 'alterar' then update erp.perfil_centros t set nivel = r.nivel, divisoes = r.divisoes, divisoes_futuras = r.divisoes_futuras from jsonb_populate_record(null::erp.perfil_centros, d) r where t.perfil_id = r.perfil_id and t.centro_custo_id = r.centro_custo_id;
    else delete from erp.perfil_centros where perfil_id = (d->>'perfil_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid; end if;
  when 'perfil_centro_divisoes' then
    if m.operacao = 'incluir' then insert into erp.perfil_centro_divisoes select * from jsonb_populate_record(null::erp.perfil_centro_divisoes, d);
    elsif m.operacao = 'alterar' then update erp.perfil_centro_divisoes t set incluir = r.incluir, nivel = r.nivel from jsonb_populate_record(null::erp.perfil_centro_divisoes, d) r where t.perfil_id = r.perfil_id and t.divisao_id = r.divisao_id;
    else delete from erp.perfil_centro_divisoes where perfil_id = (d->>'perfil_id')::uuid and divisao_id = (d->>'divisao_id')::uuid; end if;
  when 'centros_custo' then
    if m.operacao = 'incluir' then
      -- só as naturezas que ainda são ativas e do último nível; sem nenhuma, o pedido fica superado
      select coalesce(array_agg(n.id), '{}') into v_nat
        from erp.naturezas n where n.id in (select x::uuid from jsonb_array_elements_text(d->'naturezas') x)
         and n.ativa and erp.natureza_folha(n.id);
      if cardinality(v_nat) = 0 then
        update erp.mudancas_acesso set situacao = 'obsoleta', encerrada_em = clock_timestamp() where id = p_id;
        perform erp._evento_poder(p_id);
        return;
      end if;
      insert into erp.centros_custo (id, nome) values ((d->>'id')::uuid, d->>'nome');
      insert into erp.naturezas_liberadas (centro_custo_id, natureza_id) select (d->>'id')::uuid, x from unnest(v_nat) x on conflict do nothing;
    else
      update erp.centros_custo set nome = d->>'nome', ativo = (d->>'ativo')::boolean where id = (d->>'id')::uuid;
    end if;
  when 'divisoes' then
    if m.operacao = 'incluir' then
      insert into erp.divisoes (id, centro_custo_id, mae_id, nome, ativa)
      values ((d->>'id')::uuid,
              coalesce((d->>'centro_custo_id')::uuid, (select centro_custo_id from erp.divisoes where id = (d->>'mae_id')::uuid)),
              (d->>'mae_id')::uuid, d->>'nome', coalesce((d->>'ativa')::boolean, true));
      if d ? 'copiar_de' then
        insert into erp.naturezas_liberadas (centro_custo_id, divisao_id, natureza_id)
        select l.centro_custo_id, (d->>'id')::uuid, l.natureza_id from erp.naturezas_liberadas l, erp._origem_naturezas(d) o
         where l.centro_custo_id = o.o_centro and l.divisao_id is not distinct from o.o_divisao;
      else
        -- só as que ainda são ativas e do último nível (pode ter mudado enquanto o pedido esperava)
        insert into erp.naturezas_liberadas (centro_custo_id, divisao_id, natureza_id)
        select distinct (select centro_custo_id from erp.divisoes where id = (d->>'id')::uuid), (d->>'id')::uuid, n.id
          from erp.naturezas n where n.id in (select x::uuid from jsonb_array_elements_text(d->'naturezas') x)
           and n.ativa and erp.natureza_folha(n.id)
        on conflict do nothing;
      end if;
      -- o nível de cima (ou o centro) deixa de ter lista: vale a soma das de baixo
      delete from erp.naturezas_liberadas
       where centro_custo_id = (select centro_custo_id from erp.divisoes where id = (d->>'id')::uuid)
         and divisao_id is not distinct from (d->>'mae_id')::uuid;
    elsif d->'mae_id' is distinct from m.antes->'mae_id' or d ? 'recriar' then
      -- mover galho: confere de novo (pode ter mudado enquanto o pedido esperava); não cabe mais, fica superado.
      -- S-149: um mover de cada vez por centro, para dois aprovados juntos não validarem sobre o mesmo estado
      perform pg_advisory_xact_lock(hashtextextended('erp.mover_galho:' || (select centro_custo_id::text from erp.divisoes where id = (d->>'id')::uuid), 0));
      begin
        perform erp._validar_mover(d);
      exception when raise_exception then
        update erp.mudancas_acesso set situacao = 'obsoleta', encerrada_em = clock_timestamp() where id = p_id;
        perform erp._evento_poder(p_id);
        return;
      end;
      perform erp._mover_divisao(d);
    else update erp.divisoes set nome = d->>'nome', ativa = (d->>'ativa')::boolean where id = (d->>'id')::uuid; end if;
  when 'nucleo_centros' then
    if m.operacao = 'incluir' then
      insert into erp.nucleo_centros (nucleo_economico_id, centro_custo_id, ligado)
      values ((d->>'nucleo_economico_id')::uuid, (d->>'centro_custo_id')::uuid, true);
    elsif m.operacao = 'alterar' then
      update erp.nucleo_centros set ligado = true
       where nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid;
    else raise exception 'O vínculo do centro com o núcleo não se apaga; desligue'; end if;
  when 'perfil_naturezas' then
    if m.operacao = 'incluir' then insert into erp.perfil_naturezas select * from jsonb_populate_record(null::erp.perfil_naturezas, d);
    elsif m.operacao = 'excluir' then delete from erp.perfil_naturezas where perfil_id = (d->>'perfil_id')::uuid and natureza_id = (d->>'natureza_id')::uuid;
    else raise exception 'Linha de natureza do modelo não se altera: exclua e inclua'; end if;
  when 'atribuicoes' then
    if m.operacao = 'incluir' then
      insert into erp.atribuicoes (id, user_id, perfil_id, escopo, inicio, fim)
      select r.id, r.user_id, r.perfil_id, r.escopo, coalesce((d->>'inicio')::date, current_date), r.fim
        from jsonb_populate_record(null::erp.atribuicoes, d) r;
    elsif m.operacao = 'alterar' then update erp.atribuicoes t set perfil_id = r.perfil_id, escopo = r.escopo, inicio = r.inicio, fim = r.fim from jsonb_populate_record(null::erp.atribuicoes, d) r where t.id = r.id;
    else delete from erp.atribuicoes where id = (d->>'id')::uuid; end if;
  when 'atribuicao_tipos' then
    if m.operacao = 'incluir' then insert into erp.atribuicao_tipos select * from jsonb_populate_record(null::erp.atribuicao_tipos, d);
    elsif m.operacao = 'excluir' then delete from erp.atribuicao_tipos where atribuicao_id = (d->>'atribuicao_id')::uuid and tipo_nucleo = d->>'tipo_nucleo';
    else raise exception 'Tipo da atribuição não se altera: exclua e inclua'; end if;
  when 'atribuicao_nucleos' then
    if m.operacao = 'incluir' then insert into erp.atribuicao_nucleos select * from jsonb_populate_record(null::erp.atribuicao_nucleos, d);
    elsif m.operacao = 'alterar' then update erp.atribuicao_nucleos t set incluir = r.incluir from jsonb_populate_record(null::erp.atribuicao_nucleos, d) r where t.atribuicao_id = r.atribuicao_id and t.nucleo_economico_id = r.nucleo_economico_id;
    else delete from erp.atribuicao_nucleos where atribuicao_id = (d->>'atribuicao_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid; end if;
  when 'excecoes_centro' then
    if m.operacao = 'incluir' then insert into erp.excecoes_centro select * from jsonb_populate_record(null::erp.excecoes_centro, d);
    elsif m.operacao = 'alterar' then update erp.excecoes_centro t set nivel = r.nivel, fim = r.fim from jsonb_populate_record(null::erp.excecoes_centro, d) r where t.user_id = r.user_id and t.nucleo_economico_id = r.nucleo_economico_id and t.centro_custo_id = r.centro_custo_id;
    else delete from erp.excecoes_centro where user_id = (d->>'user_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid; end if;
  when 'excecoes_divisao' then
    if m.operacao = 'incluir' then insert into erp.excecoes_divisao select * from jsonb_populate_record(null::erp.excecoes_divisao, d);
    elsif m.operacao = 'alterar' then update erp.excecoes_divisao t set nivel = r.nivel, fim = r.fim from jsonb_populate_record(null::erp.excecoes_divisao, d) r where t.user_id = r.user_id and t.nucleo_economico_id = r.nucleo_economico_id and t.divisao_id = r.divisao_id;
    else delete from erp.excecoes_divisao where user_id = (d->>'user_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and divisao_id = (d->>'divisao_id')::uuid; end if;
  when 'excecoes_natureza' then
    if m.operacao = 'incluir' then insert into erp.excecoes_natureza select * from jsonb_populate_record(null::erp.excecoes_natureza, d);
    elsif m.operacao = 'alterar' then update erp.excecoes_natureza t set efeito = r.efeito, fim = r.fim from jsonb_populate_record(null::erp.excecoes_natureza, d) r where t.id = r.id;
    else delete from erp.excecoes_natureza where id = (d->>'id')::uuid; end if;
  when 'centro_diretores' then
    if m.operacao = 'incluir' then insert into erp.centro_diretores select * from jsonb_populate_record(null::erp.centro_diretores, d);
    elsif m.operacao = 'excluir' then delete from erp.centro_diretores where centro_custo_id = (d->>'centro_custo_id')::uuid and user_id = (d->>'user_id')::uuid;
    else raise exception 'Diretor da área não se altera: exclua e inclua'; end if;
  when 'centro_aprovadores' then
    if m.operacao = 'incluir' then insert into erp.centro_aprovadores select * from jsonb_populate_record(null::erp.centro_aprovadores, d);
    elsif m.operacao = 'excluir' then delete from erp.centro_aprovadores where centro_custo_id = (d->>'centro_custo_id')::uuid and user_id = (d->>'user_id')::uuid;
    else raise exception 'Gestor da área não se altera: exclua e inclua'; end if;
  when 'listas_financeiro' then
    if m.operacao = 'incluir' then
      insert into erp.listas_financeiro (lista, user_id, aprova_proprio, avisa_proprio, centros)
      select r.lista, r.user_id, coalesce(r.aprova_proprio, false), coalesce(r.avisa_proprio, true), coalesce(r.centros, '{}')
        from jsonb_populate_record(null::erp.listas_financeiro, d) r;
    elsif m.operacao = 'excluir' then delete from erp.listas_financeiro where lista = d->>'lista' and user_id = (d->>'user_id')::uuid;
    else update erp.listas_financeiro t set aprova_proprio = r.aprova_proprio, avisa_proprio = r.avisa_proprio, centros = coalesce(r.centros, t.centros)
           from jsonb_populate_record(null::erp.listas_financeiro, d) r where t.lista = r.lista and t.user_id = r.user_id; end if;
  when 'tipos_nucleo' then
    if m.operacao = 'incluir' then
      insert into erp.tipos_nucleo (codigo, nome, exige_empreendimento, ativo)
      select r.codigo, r.nome, coalesce(r.exige_empreendimento, false), coalesce(r.ativo, true) from jsonb_populate_record(null::erp.tipos_nucleo, d) r;
    elsif m.operacao = 'alterar' then update erp.tipos_nucleo t set nome = r.nome, exige_empreendimento = r.exige_empreendimento, ativo = r.ativo from jsonb_populate_record(null::erp.tipos_nucleo, d) r where t.codigo = r.codigo;
    else delete from erp.tipos_nucleo where codigo = d->>'codigo'; end if;
  when 'aprovadores_acesso' then
    if m.operacao = 'incluir' then insert into erp.aprovadores_acesso values ((d->>'user_id')::uuid);
    elsif m.operacao = 'excluir' then delete from erp.aprovadores_acesso where user_id = (d->>'user_id')::uuid;
    else raise exception 'Aprovador de acesso não se altera: exclua e inclua'; end if;
  when 'regra_acesso' then update erp.regra_acesso set minimo = (d->>'minimo')::int, sucessao_dias = (d->>'sucessao_dias')::int;
  when 'naturezas' then update erp.naturezas set restrita = (d->>'restrita')::boolean, mae_id = (d->>'mae_id')::uuid where id = (d->>'id')::uuid;
  when 'nucleos_economicos' then update erp.nucleos_economicos set tipo = d->>'tipo' where id = (d->>'id')::uuid;
  when 'usuarios' then update erp.usuarios set papel = d->>'papel', contador = (d->>'contador')::boolean, ativo = (d->>'ativo')::boolean where id = (d->>'id')::uuid;
  end case;
  update erp.mudancas_acesso set situacao = 'aplicada', encerrada_em = clock_timestamp() where id = p_id;
  perform erp._evento_poder(p_id);
end $$;
$f$);

-- ---------------------------------------------------------------------------------------------
-- 6. Donos e quem executa
-- ---------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['erp._divisao_em_uso(uuid)', 'erp._validar_mover(jsonb)', 'erp._copiar_galho(uuid, uuid, uuid)',
                           'erp._mover_divisao(jsonb)', 'erp.previa_mover(uuid, uuid)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  end loop;
end $$;
grant execute on function erp._divisao_em_uso(uuid) to erp_acesso, erp_conferencia;
grant execute on function erp._validar_mover(jsonb) to erp_acesso;
grant execute on function erp._copiar_galho(uuid, uuid, uuid), erp._mover_divisao(jsonb) to erp_acesso;
grant execute on function erp.previa_mover(uuid, uuid) to authenticated;
select pg_temp.dono('erp._divisao_em_uso(uuid)', 'erp_conferencia');
select pg_temp.dono('erp._validar_mover(jsonb)', 'erp_conferencia');
select pg_temp.dono('erp.previa_mover(uuid, uuid)', 'erp_conferencia');

-- ---------------------------------------------------------------------------------------------
-- 7. API: a prévia para a tela (o pedido vai pelo api.pedir_divisao, operação alterar com mae_id e recriar)
-- ---------------------------------------------------------------------------------------------
create function api.previa_mover(p_divisao uuid, p_destino uuid) returns jsonb language sql stable security invoker
set search_path = pg_catalog, pg_temp as $$ select erp.previa_mover(p_divisao, p_destino) $$;
revoke execute on function api.previa_mover(uuid, uuid) from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke execute on function api.previa_mover(uuid, uuid) from anon; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then revoke execute on function api.previa_mover(uuid, uuid) from service_role; end if;
end $$;
grant execute on function api.previa_mover(uuid, uuid) to authenticated;

-- conferência antes do commit
do $$ begin
  if exists (select 1 from pg_namespace n where n.nspname = 'erp'
              and (has_schema_privilege('erp_acesso', n.oid, 'create') or has_schema_privilege('erp_conferencia', n.oid, 'create'))) then
    raise exception 'Conferência: create no esquema sobrou';
  end if;
end $$;
revoke erp_conferencia, erp_acesso from current_user;
commit;

-- Depois do commit (devem dar true)
select has_function_privilege('authenticated', 'api.previa_mover(uuid, uuid)', 'EXECUTE') as tela_na_api,
       not has_function_privilege('anon', 'api.previa_mover(uuid, uuid)', 'EXECUTE') as anon_fora,
       not has_function_privilege('authenticated', 'erp._validar_mover(jsonb)', 'EXECUTE') as interna_fechada,
       (select pg_get_userbyid(proowner) = 'erp_conferencia' from pg_proc where oid = 'erp.previa_mover(uuid, uuid)'::regprocedure) as dono_certo,
       position('mover galho' in pg_get_functiondef('erp.tg_divisao()'::regprocedure)) > 0 as gatilho_novo;

-- Para desfazer: não há volta simples (recria funções do pedido de acesso). Recriar o bkm_dev a partir das migrations sem esta.
