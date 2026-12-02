-- bkm_dev, 2/dez/2026: pedido de compra, parte 4, o que as telas do pedido leem e gravam (migration
-- 20261202000400). Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration (as funções
-- recriadas conferem antes que a versão no banco é a esperada). O script só se dá o papel dono da função nova (sem herdar,
-- só set) durante a transação e o tira antes do commit.
begin;
grant erp_conferencia to current_user with inherit false, set true;

-- Pedido de compra, parte 4: o que as telas do pedido leem e gravam (plano aprovado pelo Moises em 2/12/2026, "Ok";
-- "siga" para a parte 4 no mesmo dia).
--
-- 1. api.pedidos e api.pedido: a lista e o detalhe do pedido, com o estado (em aprovação, aprovado, recusado,
--    encerrado, cancelado), o que já foi lançado de nota e o saldo, quem aprova cada alçada e o voto de cada vaga, as
--    parcelas, os itens, a forma de pagamento e os títulos do pedido. Rodam com o login e o RLS de quem chama.
-- 2. api.salvar_pedido: novo e alterar numa chamada só (o pedido, o rateio, os itens, as parcelas e a forma de
--    pagamento). O valor do pedido é a soma dos itens; as parcelas têm de somar o mesmo. As regras de sempre continuam
--    no banco: o que volta à aprovação (versão nova) é decidido pelos gatilhos da parte 1, e as alçadas pela parte 2.
--    Só regrava o rateio, os itens, as parcelas e a forma quando mudaram, para não pedir aprovação de novo à toa.
-- 3. api.encerrar_pedido: o pedido sem nota nenhuma é cancelado; com nota, encerrado (o saldo que sobrou não se usa
--    mais). Nos dois casos as previsões abertas saem (parte 1).
-- 4. Para aprovar: api.aprovacoes passa a trazer o pedido em aprovação (uma linha por pedido; a decisão escolhe a
--    alçada da vez, como na parte 2) e marca o voto que é o ateste do recebimento do título dispensado pelo pedido
--    (coluna nova "ateste", com o número do pedido). api.decidir e a simulação da vez aceitam o tipo 'pedido'.
-- Portabilidade: SQL e plpgsql padrão.

-- ---------------------------------------------------------------------------------------------
-- 0. Ferramentas da migration (só nesta sessão; as mesmas das migrations anteriores)
-- ---------------------------------------------------------------------------------------------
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
create function pg_temp.dono(p_fn regprocedure, p_dono text) returns void language plpgsql as $$
declare v_esq text := (select n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = p_fn);
        v_dar boolean := not has_schema_privilege(p_dono, v_esq, 'create');
begin
  if v_dar then execute format('grant create on schema %I to %I', v_esq, p_dono); end if;
  execute format('alter function %s owner to %I', p_fn, p_dono);
  if v_dar then execute format('revoke create on schema %I from %I', v_esq, p_dono); end if;
end $$;
create function pg_temp.fechar(f regprocedure, p_api boolean) returns void language plpgsql as $$
begin
  execute format('revoke execute on function %s from public', f);
  if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute format(case when p_api then 'grant execute on function %s to authenticated' else 'revoke execute on function %s from authenticated' end, f);
  end if;
  execute format('grant execute on function %s to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config', f);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 1. A lista e o detalhe
-- ---------------------------------------------------------------------------------------------
-- O que já foi lançado de nota no pedido (a mesma conta de api.pedido_para_titulo e da dispensa): notas lançadas e
-- títulos sem nota não cancelados. Conta tudo, sem o RLS de quem chama (revisão de segurança S-155, 2/12/2026: pela
-- RLS, quem não vê uma nota do pedido cancelaria o pedido que tem nota). _total não é da API; pedido_lancado só
-- responde a quem vê o pedido.
create function erp._pedido_lancado_total(p_id uuid) returns numeric language sql stable as $$
  select coalesce((select sum(d.valor_bruto) from erp.documentos_fiscais d where d.compromisso_id = p_id and d.situacao = 'lancado'), 0)
       + coalesce((select sum(t.valor) from erp.titulos t
                    where t.compromisso_id = p_id and t.documento_id is null and t.tipo = 'fornecedor' and t.situacao <> 'cancelado'), 0) $$;
create function erp.pedido_lancado(p_id uuid) returns numeric language sql stable as $$
  select case when erp.vejo_compromisso(p_id) then erp._pedido_lancado_total(p_id) end $$;

-- O pedido com nota lançada não se cancela, nem por update direto (S-155): cancelado sai da janela de 30 dias contra o
-- fracionamento. Encerra-se. O resto da guarda é a da parte 1.
select pg_temp.recriar('erp.tg_pedido_guarda()'::regprocedure, '1fa0c569004e342bb058093482c76e05',
$def$create or replace function erp.tg_pedido_guarda() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    if new.tipo = 'pedido' and new.valor_total is null then raise exception 'Informe o valor do pedido'; end if;
    return new;
  end if;
  if (old.tipo = 'pedido') <> (new.tipo = 'pedido') then raise exception 'O pedido de compra não muda de tipo'; end if;
  if new.tipo <> 'pedido' then return new; end if;
  if new.numero is distinct from old.numero then raise exception 'O número do pedido não muda'; end if;
  if new.valor_total is null then raise exception 'Informe o valor do pedido'; end if;
  if old.situacao <> 'ativo' and new.situacao is distinct from old.situacao then
    raise exception 'O pedido cancelado ou encerrado não volta; lance outro';
  end if;
  if new.situacao = 'cancelado' and old.situacao <> 'cancelado' and erp._pedido_lancado_total(new.id) > 0 then
    raise exception 'O pedido com nota lançada não se cancela: encerre o pedido';
  end if;
  return new;
end $$$def$);

-- O estado do pedido para a tela: cancelado, encerrado, aprovado (na versão atual), recusado (na versão atual) ou
-- aprovacao. Lê pelo RLS de quem chama.
create function erp.pedido_estado(c erp.compromissos) returns text language sql stable set search_path = pg_catalog, pg_temp as $$
  select case
    when c.situacao <> 'ativo' then c.situacao
    when exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao) then 'aprovado'
    when exists (select 1 from erp.pedido_votos v where v.compromisso_id = c.id and v.versao = c.aprovacao_versao and not v.aprovado) then 'recusado'
    else 'aprovacao' end $$;

create function api.pedidos()
returns table (id uuid, numero text, estado text, aprovado_antes boolean, fornecedor text, descricao text, valor numeric,
               lancado numeric, saldo numeric, proxima date, empresa text, areas text, naturezas text, dispensa boolean,
               esperando text, lancado_por text, criado_em timestamptz, meu boolean, posso_alterar boolean)
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select c.id, c.numero, erp.pedido_estado(c),
         exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao < c.aprovacao_versao),
         pe.nome, c.descricao, c.valor_total, x.lancado, c.valor_total - x.lancado,
         coalesce((select min(p.data_prevista) from erp.pedido_parcelas p where p.compromisso_id = c.id and p.data_prevista >= current_date),
                  (select max(p.data_prevista) from erp.pedido_parcelas p where p.compromisso_id = c.id)),
         (select coalesce(em.apelido, y.nome) from erp.empresas em join erp.pessoas y on y.id = em.pessoa_id where em.id = c.empresa_id),
         (select string_agg(distinct erp.area_linha(r.centro_custo_id, r.divisao_id, r.subdivisao_id), ', ')
            from erp.compromisso_rateios r where r.compromisso_id = c.id),
         (select string_agg(distinct vn.nome, ', ') from erp.compromisso_rateios r join erp.v_naturezas vn on vn.id = r.natureza_id
           where r.compromisso_id = c.id),
         coalesce((select bool_and(a.dispensa_titulo) from erp.pedido_alcadas a
                    where a.compromisso_id = c.id and a.versao = c.aprovacao_versao), false),
         (select string_agg(distinct erp.rotulo_vaga(a.fases[i]), ', ')
            from erp.pedido_alcadas a, generate_subscripts(a.fases, 1) i
           where a.compromisso_id = c.id and a.versao = c.aprovacao_versao
             and not exists (select 1 from erp.pedido_votos v where v.alcada_id = a.id and v.fase = i)),
         (select u.nome from erp.usuarios u where u.id = c.criado_por), c.criado_em, c.criado_por = erp.eu(),
         erp.escrevo() and erp.lanco_compromisso(c.id) and c.situacao = 'ativo'
    from erp.compromissos c
    left join erp.pessoas pe on pe.id = c.pessoa_id
    cross join lateral (select erp.pedido_lancado(c.id) as lancado) x
   where c.tipo = 'pedido' $$;

create function api.pedido(p_id uuid) returns jsonb
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'id', c.id, 'numero', c.numero, 'empresa', c.empresa_id,
    'empresa_nome', (select coalesce(em.apelido, y.nome) from erp.empresas em join erp.pessoas y on y.id = em.pessoa_id where em.id = c.empresa_id),
    'descricao', c.descricao, 'data', c.inicio, 'situacao', c.situacao, 'estado', erp.pedido_estado(c), 'versao', c.aprovacao_versao,
    'aprovado_antes', exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao < c.aprovacao_versao),
    'valor', c.valor_total, 'lancado', x.lancado, 'saldo', c.valor_total - x.lancado,
    'fornecedor', (select jsonb_build_object('id', pe.id, 'nome', pe.nome, 'nome_fantasia', pe.nome_fantasia, 'documento', pe.documento, 'tipo', pe.tipo)
                     from erp.pessoas pe where pe.id = c.pessoa_id),
    'rateio', coalesce((select jsonb_agg(jsonb_build_object('nucleo', r.nucleo_economico_id, 'centro', r.centro_custo_id,
                          'divisao', coalesce(r.subdivisao_id, r.divisao_id), 'natureza', r.natureza_id, 'percentual', r.percentual,
                          'area', erp.area_linha(r.centro_custo_id, r.divisao_id, r.subdivisao_id),
                          'natureza_nome', (select vn.caminho from erp.v_naturezas vn where vn.id = r.natureza_id))
                          order by r.percentual desc, r.id)
                         from erp.compromisso_rateios r where r.compromisso_id = c.id), '[]'::jsonb),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('descricao', i.descricao, 'unidade', i.unidade, 'quantidade', i.quantidade,
                         'preco_unitario', i.preco_unitario, 'valor', i.valor) order by i.ordem, i.id)
                        from erp.pedido_itens i where i.compromisso_id = c.id), '[]'::jsonb),
    'parcelas', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'data', p.data_prevista, 'valor', p.valor) order by p.numero)
                           from erp.pedido_parcelas p where p.compromisso_id = c.id), '[]'::jsonb),
    'pagamento', (select jsonb_build_object('modo', g.modo, 'pix_tipo', g.pix_tipo, 'pix_chave', g.pix_chave,
                           'banco', g.banco, 'agencia', g.agencia, 'agencia_digito', g.agencia_digito, 'conta', g.conta,
                           'conta_digito', g.conta_digito, 'conta_tipo', g.conta_tipo,
                           'titular_documento', g.titular_documento, 'excecao', g.excecao)
                    from erp.compromisso_pagamentos g where g.compromisso_id = c.id),
    'dispensa', coalesce((select bool_and(a.dispensa_titulo) from erp.pedido_alcadas a
                           where a.compromisso_id = c.id and a.versao = c.aprovacao_versao), false),
    -- quem aprova cada alçada da versão atual e o voto de cada vaga
    'alcadas', coalesce((select jsonb_agg(jsonb_build_object(
                  'area', case a.origem when 'pj' then 'PJ' when 'sem_centro' then 'Sem centro'
                                        else coalesce(erp.area_linha(a.centro_custo_id, a.divisao_id, null), 'Geral') end,
                  'natureza', (select vn.caminho from erp.v_naturezas vn where vn.id = a.natureza_id),
                  'origem', a.origem, 'paralelo', a.paralelo, 'dispensa', a.dispensa_titulo,
                  'falta_aprovadores', a.falta_aprovadores, 'valor', a.valor_parte,
                  'vagas', (select jsonb_agg(jsonb_build_object('vaga', erp.rotulo_vaga(a.fases[i]),
                              'voto', (select jsonb_build_object('aprovado', v.aprovado, 'em', v.em, 'justificativa', v.justificativa,
                                                                 'por', (select u.nome from erp.usuarios u where u.id = v.por))
                                         from erp.pedido_votos v where v.alcada_id = a.id and v.fase = i)) order by i)
                              from generate_subscripts(a.fases, 1) i))
                  order by a.origem, a.centro_custo_id, a.divisao_id nulls first, a.natureza_id nulls first)
                  from erp.pedido_alcadas a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao), '[]'::jsonb),
    'titulos', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'valor', t.valor, 'emissao', t.emissao,
                           'etapa', erp.etapa_titulo(t.id), 'situacao', t.situacao,
                           'documento', (select case d.tipo when 'nfse' then 'NFS-e' when 'nfe' then 'NF-e' when 'fatura' then 'Fatura'
                                                  when 'boleto' then 'Boleto' when 'recibo' then 'Recibo' else 'Documento' end || ' ' || d.numero
                                           from erp.documentos_fiscais d where d.id = t.documento_id))
                           order by t.emissao desc, t.criado_em desc)
                          from erp.titulos t where t.compromisso_id = c.id and t.tipo = 'fornecedor'), '[]'::jsonb),
    'previsoes_abertas', (select count(*) from erp.previsoes p where p.compromisso_id = c.id and p.situacao = 'aberta'),
    'lancado_por', (select u.nome from erp.usuarios u where u.id = c.criado_por), 'criado_em', c.criado_em,
    'alterado_por', (select u.nome from erp.usuarios u where u.id = c.alterado_por),
    'meu', c.criado_por = erp.eu(),
    'posso_alterar', erp.escrevo() and erp.lanco_compromisso(c.id) and c.situacao = 'ativo')
    from erp.compromissos c
    cross join lateral (select erp.pedido_lancado(c.id) as lancado) x
   where c.id = p_id and c.tipo = 'pedido' $$;

-- ---------------------------------------------------------------------------------------------
-- 2. Novo e alterar
-- ---------------------------------------------------------------------------------------------
-- { id?, empresa, fornecedor, descricao, data?, rateio: [{nucleo, centro, divisao? (o último nível), natureza, percentual}],
--   itens: [{descricao, unidade?, quantidade, preco_unitario}], parcelas: [{data, valor}],
--   pagamento?: {modo, pix_tipo?, pix_chave?, banco?, ...} (nulo tira a forma; ausente não mexe) }
create function api.salvar_pedido(p jsonb) returns uuid language plpgsql volatile security invoker
set search_path = pg_catalog, pg_temp as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; l jsonb; v_div uuid; v_raiz uuid; v_novo jsonb; v_velho jsonb; n int;
        v_valor numeric; v_parc numeric;
begin
  perform erp.exigir_editor();
  if nullif(p->>'empresa', '') is null then raise exception 'Informe a empresa'; end if;
  if nullif(p->>'fornecedor', '') is null then raise exception 'Informe o fornecedor'; end if;
  if length(trim(coalesce(p->>'descricao', ''))) = 0 then raise exception 'Informe a descrição'; end if;
  if jsonb_typeof(p->'rateio') is distinct from 'array' or jsonb_array_length(p->'rateio') = 0 then raise exception 'Informe onde entra (o rateio)'; end if;
  if jsonb_typeof(p->'itens') is distinct from 'array' or jsonb_array_length(p->'itens') = 0 then raise exception 'Informe pelo menos um item'; end if;
  if jsonb_typeof(p->'parcelas') is distinct from 'array' or jsonb_array_length(p->'parcelas') = 0 then raise exception 'Informe pelo menos uma parcela'; end if;
  if exists (select 1 from jsonb_array_elements(p->'itens') i
              where length(trim(coalesce(i->>'descricao', ''))) = 0 or coalesce((i->>'quantidade')::numeric, 0) <= 0
                 or coalesce((i->>'preco_unitario')::numeric, 0) <= 0) then
    raise exception 'Cada item precisa de descrição, quantidade e preço';
  end if;
  if exists (select 1 from jsonb_array_elements(p->'parcelas') x
              where nullif(x->>'data', '') is null or coalesce((x->>'valor')::numeric, 0) <= 0) then
    raise exception 'Cada parcela precisa de data e valor';
  end if;
  -- o valor do pedido é a soma dos itens, como o banco calcula cada um (quantidade × preço, em centavos)
  select sum(round((i->>'quantidade')::numeric * (i->>'preco_unitario')::numeric, 2)) into v_valor from jsonb_array_elements(p->'itens') i;
  select sum((x->>'valor')::numeric) into v_parc from jsonb_array_elements(p->'parcelas') x;
  if v_parc <> v_valor then
    raise exception 'As parcelas somam R$ % e os itens, R$ %', translate(to_char(v_parc, 'FM999,999,999,990.00'), ',.', '.,'),
      translate(to_char(v_valor, 'FM999,999,999,990.00'), ',.', '.,');
  end if;

  if v_id is null then
    insert into erp.compromissos (empresa_id, tipo, pessoa_id, descricao, inicio, valor_total)
    values ((p->>'empresa')::uuid, 'pedido', (p->>'fornecedor')::uuid, trim(p->>'descricao'),
            coalesce(nullif(p->>'data', '')::date, current_date), v_valor)
    returning id into v_id;
  else
    update erp.compromissos c set empresa_id = (p->>'empresa')::uuid, pessoa_id = (p->>'fornecedor')::uuid,
           descricao = trim(p->>'descricao'), inicio = coalesce(nullif(p->>'data', '')::date, c.inicio), valor_total = v_valor
     where c.id = v_id and c.tipo = 'pedido' and c.situacao = 'ativo'
       and (c.empresa_id, c.pessoa_id, c.descricao, c.inicio, c.valor_total)
           is distinct from ((p->>'empresa')::uuid, (p->>'fornecedor')::uuid, trim(p->>'descricao'),
                             coalesce(nullif(p->>'data', '')::date, c.inicio), v_valor);
    get diagnostics n = row_count;
    if n = 0 and not exists (select 1 from erp.compromissos c where c.id = v_id and c.tipo = 'pedido' and c.situacao = 'ativo'
                                                              and erp.lanco_compromisso(c.id)) then
      raise exception 'Pedido não encontrado, encerrado ou sem permissão para alterar';
    end if;
  end if;

  -- o rateio: como a tela manda (divisão de último nível) e como está gravado; só regrava se mudou
  select coalesce(jsonb_agg(x order by x::text), '[]'::jsonb) into v_novo
    from (select jsonb_build_object('n', nullif(e.r->>'nucleo', ''), 'c', nullif(e.r->>'centro', ''), 'd', nullif(e.r->>'divisao', ''),
                                    'a', e.r->>'natureza', 'p', (e.r->>'percentual')::numeric) x
            from jsonb_array_elements(p->'rateio') e(r)) s;
  select coalesce(jsonb_agg(x order by x::text), '[]'::jsonb) into v_velho
    from (select jsonb_build_object('n', r.nucleo_economico_id::text, 'c', r.centro_custo_id::text,
                                    'd', coalesce(r.subdivisao_id, r.divisao_id)::text, 'a', r.natureza_id::text, 'p', r.percentual) x
            from erp.compromisso_rateios r where r.compromisso_id = v_id) s;
  if v_novo is distinct from v_velho then
    delete from erp.compromisso_rateios where compromisso_id = v_id;
    for l in select * from jsonb_array_elements(p->'rateio') loop
      v_div := nullif(l->>'divisao', '')::uuid;
      select coalesce(d.raiz_id, d.id) into v_raiz from erp.divisoes d where d.id = v_div;
      if v_div is not null and v_raiz is null then raise exception 'Divisão não encontrada'; end if;
      insert into erp.compromisso_rateios (compromisso_id, nucleo_economico_id, centro_custo_id, divisao_id, subdivisao_id, natureza_id, percentual)
      values (v_id, nullif(l->>'nucleo', '')::uuid, nullif(l->>'centro', '')::uuid, v_raiz,
              case when v_div is distinct from v_raiz then v_div end, (l->>'natureza')::uuid, (l->>'percentual')::numeric);
    end loop;
  end if;
  if not erp.rateio_completo('compromisso', v_id) then raise exception 'O rateio precisa somar 100%%'; end if;

  -- os itens, na ordem da tela
  select coalesce(jsonb_agg(jsonb_build_array(trim(i->>'descricao'), nullif(trim(i->>'unidade'), ''), (i->>'quantidade')::numeric,
                                              (i->>'preco_unitario')::numeric) order by o), '[]'::jsonb)
    into v_novo from jsonb_array_elements(p->'itens') with ordinality e(i, o);
  select coalesce(jsonb_agg(jsonb_build_array(i.descricao, i.unidade, i.quantidade, i.preco_unitario) order by i.ordem, i.id), '[]'::jsonb)
    into v_velho from erp.pedido_itens i where i.compromisso_id = v_id;
  if v_novo is distinct from v_velho then
    delete from erp.pedido_itens where compromisso_id = v_id;
    insert into erp.pedido_itens (compromisso_id, ordem, descricao, unidade, quantidade, preco_unitario)
    select v_id, o, trim(i->>'descricao'), nullif(trim(i->>'unidade'), ''), (i->>'quantidade')::numeric, (i->>'preco_unitario')::numeric
      from jsonb_array_elements(p->'itens') with ordinality e(i, o);
  end if;

  -- as parcelas, na ordem da data
  select coalesce(jsonb_agg(jsonb_build_array((x->>'data')::date, (x->>'valor')::numeric) order by (x->>'data')::date, o), '[]'::jsonb)
    into v_novo from jsonb_array_elements(p->'parcelas') with ordinality e(x, o);
  select coalesce(jsonb_agg(jsonb_build_array(pp.data_prevista, pp.valor) order by pp.numero), '[]'::jsonb)
    into v_velho from erp.pedido_parcelas pp where pp.compromisso_id = v_id;
  if v_novo is distinct from v_velho then
    delete from erp.pedido_parcelas where compromisso_id = v_id;
    insert into erp.pedido_parcelas (compromisso_id, numero, data_prevista, valor)
    select v_id, row_number() over (order by (x->>'data')::date, o), (x->>'data')::date, (x->>'valor')::numeric
      from jsonb_array_elements(p->'parcelas') with ordinality e(x, o);
  end if;

  -- a forma de pagamento (a mesma da conta recorrente): ausente não mexe, nulo tira, objeto grava se mudou
  if p ? 'pagamento' then
    if jsonb_typeof(p->'pagamento') = 'object' then
      insert into erp.compromisso_pagamentos as g (compromisso_id, modo, pix_tipo, pix_chave, banco, agencia, agencia_digito,
                                                   conta, conta_digito, conta_tipo, titular_documento, excecao)
      select v_id, x.modo, nullif(x.pix_tipo, ''), nullif(trim(x.pix_chave), ''), nullif(x.banco, ''), nullif(x.agencia, ''),
             nullif(upper(x.agencia_digito), ''), nullif(x.conta, ''), nullif(upper(x.conta_digito), ''), nullif(x.conta_tipo, ''),
             nullif(x.titular_documento, ''), nullif(trim(x.excecao), '')
        from jsonb_to_record(p->'pagamento') x(modo text, pix_tipo text, pix_chave text, banco text, agencia text,
             agencia_digito text, conta text, conta_digito text, conta_tipo text, titular_documento text, excecao text)
      on conflict (compromisso_id) do update set modo = excluded.modo, pix_tipo = excluded.pix_tipo, pix_chave = excluded.pix_chave,
        banco = excluded.banco, agencia = excluded.agencia, agencia_digito = excluded.agencia_digito, conta = excluded.conta,
        conta_digito = excluded.conta_digito, conta_tipo = excluded.conta_tipo, titular_documento = excluded.titular_documento,
        excecao = excluded.excecao
       where (g.modo, g.pix_tipo, g.pix_chave, g.banco, g.agencia, g.agencia_digito, g.conta, g.conta_digito, g.conta_tipo,
              g.titular_documento, g.excecao) is distinct from (excluded.modo, excluded.pix_tipo, excluded.pix_chave, excluded.banco,
              excluded.agencia, excluded.agencia_digito, excluded.conta, excluded.conta_digito, excluded.conta_tipo,
              excluded.titular_documento, excluded.excecao);
    else
      delete from erp.compromisso_pagamentos where compromisso_id = v_id;
    end if;
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. Encerrar: sem nota, cancelado; com nota, encerrado
-- ---------------------------------------------------------------------------------------------
create function api.encerrar_pedido(p_id uuid) returns text language plpgsql volatile security invoker
set search_path = pg_catalog, pg_temp as $$
declare v text;
begin
  perform erp.exigir_editor();
  -- a conta sem o RLS (S-155); a guarda do pedido recusa de novo o cancelado com nota
  update erp.compromissos c set situacao = case when coalesce(erp.pedido_lancado(c.id), 1) > 0 then 'encerrado' else 'cancelado' end
   where c.id = p_id and c.tipo = 'pedido' and c.situacao = 'ativo'
  returning c.situacao into v;
  if v is null then raise exception 'Pedido não encontrado, já encerrado ou sem permissão para alterar'; end if;
  return v;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Para aprovar: o pedido e o ateste do recebimento
-- ---------------------------------------------------------------------------------------------
-- A alçada do título é o ateste do recebimento de um pedido? Devolve "Pedido n", ou nulo. Lê a alçada e o pedido por
-- baixo do RLS (quem atesta pode não ver o pedido), mas só para quem vê o título.
create function erp.ateste_pedido(p_alcada uuid) returns text language sql stable as $$
  select 'Pedido ' || c.numero
    from erp.titulo_alcadas a join erp.compromissos c on c.id = a.compromisso_id
   where a.id = p_alcada and a.alcada_id is null and c.tipo = 'pedido' and erp.vejo_titulo(a.titulo_id) $$;

select pg_temp.recriar('api.decidir(text,uuid,text,text,uuid,uuid)'::regprocedure, '7456ca6bac75f32a0dfbfedc3f97504e',
$def$create or replace function api.decidir(p_tipo text, p_id uuid, p_decisao text, p_justificativa text default null,
                                       p_centro uuid default null, p_divisao uuid default null)
returns text language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if p_decisao not in ('aprovar', 'recusar', 'revisao') then raise exception 'Decisão inválida'; end if;
  if p_decisao = 'revisao' and p_tipo <> 'titulo' then raise exception 'Só o título volta para revisão'; end if;
  return case p_tipo
    when 'titulo' then erp.decidir_titulo(p_id, p_decisao = 'aprovar', nullif(trim(p_justificativa), ''), p_decisao = 'revisao', p_centro, p_divisao)
    when 'previsao' then erp.decidir_previsao(p_id, p_decisao = 'aprovar', nullif(trim(p_justificativa), ''), p_centro, p_divisao)
    when 'orcamento' then erp.decidir_orcamento(p_id, p_decisao = 'aprovar', nullif(trim(p_justificativa), ''))
    when 'contrato' then erp.decidir_compromisso(p_id, p_decisao = 'aprovar', nullif(trim(p_justificativa), ''))
    -- o pedido de compra (parte 4, 2/12/2026): a mesma decisão do cadastro, que desvia para as alçadas do pedido
    when 'pedido' then erp.decidir_compromisso(p_id, p_decisao = 'aprovar', nullif(trim(p_justificativa), ''))
    else null end;
end $$$def$);

select pg_temp.recriar('erp._simular_decisao(text,uuid,uuid,uuid)'::regprocedure, 'f478837368aa3b77b819055d38ed4ab9',
$def$create or replace function erp._simular_decisao(p_tipo text, p_id uuid, p_centro uuid, p_divisao uuid) returns text
language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  begin
    if p_tipo = 'titulo' then perform erp.decidir_titulo(p_id, true, null, false, p_centro, p_divisao);
    elsif p_tipo = 'previsao' then perform erp.decidir_previsao(p_id, true, null, p_centro, p_divisao);
    elsif p_tipo in ('contrato', 'pedido') then perform erp.decidir_compromisso(p_id, true, null);
    else raise exception 'Tipo inválido';
    end if;
    raise exception using errcode = 'P0B01', message = 'simulação';
  exception
    when sqlstate 'P0B01' then return null;
    when others then return sqlerrm;
  end;
end $$$def$);

-- api.aprovacoes ganha a coluna "ateste" e o pedido: muda o retorno, então sai e volta (confere antes a versão)
do $$ begin
  if md5(regexp_replace(regexp_replace(pg_get_functiondef('api.aprovacoes()'::regprocedure), '--[^' || chr(10) || ']*', '', 'g'), '\s+', '', 'g'))
     <> 'c30933ce93e54aea93a6f09669bd6f1f' then
    raise exception 'api.aprovacoes(): a versão no banco não é a esperada (falta migration anterior?); nada foi mudado';
  end if;
end $$;
drop function api.aprovacoes();

create function api.aprovacoes()
returns table (tipo text, id uuid, centro_id uuid, divisao_id uuid, area text, parte numeric, valor numeric,
               fornecedor text, descricao text, data date, empresa text, lancado_por text, lancado_em timestamptz,
               esperando text, vez boolean, motivo text, ateste text)
language plpgsql volatile security invoker set search_path = pg_catalog, pg_temp as $$
declare r record; v_motivo text; v_n int := 0;
begin
  -- a simulação grava (e desfaz): numa transação só de leitura (GET do PostgREST) toda linha daria "não é a vez"
  if current_setting('transaction_read_only') = 'on' then
    raise exception 'api.aprovacoes precisa de transação de escrita (chamar por POST)';
  end if;
  if not erp.escrevo() then return; end if;
  for r in select * from (
    -- títulos em aprovação: cada alçada da rodada atual que ainda falta aprovar
    select 'titulo'::text as tipo, t.id, a.centro_custo_id as centro_id, a.divisao_id,
           erp.area_linha(a.centro_custo_id, a.divisao_id, null) as area, a.valor_no_centro as parte, t.valor,
           pe.nome as fornecedor,
           coalesce((select case d.tipo when 'nfse' then 'NFS-e' when 'nfe' then 'NF-e' when 'fatura' then 'Fatura'
                                        when 'boleto' then 'Boleto' when 'iptu' then 'IPTU' when 'itbi' then 'ITBI' when 'darf' then 'DARF' when 'darm' then 'DARM' when 'dare' then 'DARE' when 'guia' then 'Guia' when 'recibo' then 'Recibo' else 'Documento' end
                            || ' ' || d.numero from erp.documentos_fiscais d where d.id = t.documento_id), t.descricao) as descricao,
           coalesce((select min(pa.vencimento) from erp.parcelas pa where pa.titulo_id = t.id and erp.parcela_saldo(pa.id) > 0),
                    (select max(pa.vencimento) from erp.parcelas pa where pa.titulo_id = t.id)) as data,
           (select coalesce(em.apelido, x.nome) from erp.empresas em join erp.pessoas x on x.id = em.pessoa_id where em.id = t.empresa_id) as empresa,
           (select u.nome from erp.usuarios u where u.id = t.criado_por) as lancado_por, t.criado_em as lancado_em,
           (select string_agg(erp.rotulo_vaga(v), case when a.paralelo then ' e ' else ', depois ' end order by o)
              from unnest(a.vagas_pendentes) with ordinality x(v, o)) as esperando,
           -- o voto que é o ateste do recebimento do título dispensado pelo pedido (parte 3)
           erp.ateste_pedido(a.alcada_id) as ateste
      from erp.titulos t
      join erp.v_titulo_alcadas a on a.titulo_id = t.id and a.situacao = 'pendente'
      join erp.pessoas pe on pe.id = t.pessoa_id
     where t.sentido = 'pagar' and t.situacao = 'aberto' and erp.etapa_titulo(t.id) = 'aprovacao'
    union all
    -- previsões lançadas à mão: cada alçada que falta aprovar
    select 'previsao', p.id, a.centro_custo_id, a.divisao_id, erp.area_linha(a.centro_custo_id, a.divisao_id, null), a.valor, p.valor,
           (select x.nome from erp.pessoas x where x.id = p.pessoa_id),
           coalesce(p.descricao, (select vn.caminho from erp.v_naturezas vn where vn.id = p.natureza_id)),
           p.data_prevista,
           (select coalesce(em.apelido, x.nome) from erp.empresas em join erp.pessoas x on x.id = em.pessoa_id where em.id = p.empresa_id),
           (select u.nome from erp.usuarios u where u.id = p.criada_por), p.criada_em,
           (select string_agg(erp.rotulo_vaga(a.fases[i]), case when a.paralelo then ' e ' else ', depois ' end order by i)
              from generate_subscripts(a.fases, 1) i
             where not exists (select 1 from erp.previsao_aprovacoes v where v.alcada_id = a.id and v.fase = i and v.aprovado)),
           null::text
      from erp.previsoes p
      join erp.previsao_alcadas a on a.previsao_id = p.id
     where p.sentido = 'pagar' and p.situacao = 'aberta' and not erp.previsao_aprovada_vista(p.id)
       and not exists (select 1 from erp.previsao_aprovacoes v where v.previsao_id = p.id and not v.aprovado)
       and exists (select 1 from generate_subscripts(a.fases, 1) i
                    where not exists (select 1 from erp.previsao_aprovacoes v where v.alcada_id = a.id and v.fase = i and v.aprovado))
    union all
    -- contratos recorrentes ativos, na versão atual, ainda não aprovados nem recusados
    select 'contrato', c.id, null, null,
           (select string_agg(distinct erp.area_linha(cr.centro_custo_id, cr.divisao_id, cr.subdivisao_id), ', ')
              from erp.compromisso_rateios cr where cr.compromisso_id = c.id),
           null, coalesce(c.valor_periodo, c.faixa_mensal, c.valor_total),
           (select x.nome from erp.pessoas x where x.id = c.pessoa_id), c.descricao, c.inicio,
           (select coalesce(em.apelido, x.nome) from erp.empresas em join erp.pessoas x on x.id = em.pessoa_id where em.id = c.empresa_id),
           (select u.nome from erp.usuarios u where u.id = c.criado_por), c.criado_em,
           (select string_agg(case when v.vaga = 'AREA' then 'gestor de ' || (select cc.nome from erp.centros_custo cc where cc.id = v.centro_custo_id)
                                   else erp.rotulo_vaga(v.vaga) end, ' e ' order by v.vaga, v.centro_custo_id)
              from (select 'AREA'::text as vaga, r0.centro_custo_id
                      from (select distinct cr.centro_custo_id from erp.compromisso_rateios cr
                             where cr.compromisso_id = c.id and cr.centro_custo_id is not null) r0
                     where exists (select 1 from erp.centro_aprovadores ca where ca.centro_custo_id = r0.centro_custo_id)
                    union all select 'FIN', null::uuid) v   -- as vagas de erp.compromisso_vagas, que só o banco executa
             where not exists (select 1 from erp.compromisso_aprovacoes x where x.compromisso_id = c.id and x.versao = c.aprovacao_versao
                                 and x.aprovado and x.vaga = v.vaga and x.centro_custo_id is not distinct from v.centro_custo_id)),
           null::text
      from erp.compromissos c
     where c.tipo in ('contrato', 'assinatura', 'consumo') and c.situacao = 'ativo' and not erp.contrato_aprovado_visto(c.id)
       and not exists (select 1 from erp.compromisso_aprovacoes x where x.compromisso_id = c.id and x.versao = c.aprovacao_versao and not x.aprovado)
    union all
    -- pedidos de compra ativos, com as alçadas da versão atual, ainda não aprovados nem recusados (parte 4, 2/12/2026);
    -- uma linha por pedido: a decisão escolhe a alçada em que a pessoa tem a vez
    select 'pedido', c.id, null, null,
           (select string_agg(distinct erp.area_linha(cr.centro_custo_id, cr.divisao_id, cr.subdivisao_id), ', ')
              from erp.compromisso_rateios cr where cr.compromisso_id = c.id),
           null, c.valor_total,
           (select x.nome from erp.pessoas x where x.id = c.pessoa_id), 'Pedido ' || c.numero || ' · ' || c.descricao,
           (select min(pp.data_prevista) from erp.pedido_parcelas pp where pp.compromisso_id = c.id),
           (select coalesce(em.apelido, x.nome) from erp.empresas em join erp.pessoas x on x.id = em.pessoa_id where em.id = c.empresa_id),
           (select u.nome from erp.usuarios u where u.id = c.criado_por), c.criado_em,
           (select string_agg(distinct erp.rotulo_vaga(pa.fases[i]), ', ')
              from erp.pedido_alcadas pa, generate_subscripts(pa.fases, 1) i
             where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao
               and not exists (select 1 from erp.pedido_votos v where v.alcada_id = pa.id and v.fase = i)),
           null::text
      from erp.compromissos c
     where c.tipo = 'pedido' and c.situacao = 'ativo'
       and exists (select 1 from erp.pedido_alcadas pa where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao)
       and not exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao)
       and not exists (select 1 from erp.pedido_votos v where v.compromisso_id = c.id and v.versao = c.aprovacao_versao and not v.aprovado)
    ) l order by l.data nulls last, l.lancado_em, l.id
  loop
    -- cada simulação é uma subtransação com xid; acima de 64 numa transação o cache de subtransações estoura e deixa
    -- os snapshots de todas as sessões mais lentos. Simula as 50 mais antigas; as demais aparecem sem a vez.
    v_n := v_n + 1;
    v_motivo := case when v_n <= 50 then erp._simular_decisao(r.tipo, r.id, r.centro_id, r.divisao_id)
                     else 'Há mais de 50 itens esperando aprovação: decida os mais antigos para ver a vez nestes.' end;
    tipo := r.tipo; id := r.id; centro_id := r.centro_id; divisao_id := r.divisao_id; area := r.area; parte := r.parte;
    valor := r.valor; fornecedor := r.fornecedor; descricao := r.descricao; data := r.data; empresa := r.empresa;
    lancado_por := r.lancado_por; lancado_em := r.lancado_em; esperando := r.esperando;
    vez := v_motivo is null; motivo := v_motivo; ateste := r.ateste;
    return next;
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Segurança: quem executa
-- ---------------------------------------------------------------------------------------------
select pg_temp.fechar('erp._pedido_lancado_total(uuid)', false);
select pg_temp.fechar('erp.pedido_lancado(uuid)', true);
select pg_temp.fechar('erp.pedido_estado(erp.compromissos)', true);
select pg_temp.fechar('api.pedidos()', true);
select pg_temp.fechar('api.pedido(uuid)', true);
select pg_temp.fechar('api.salvar_pedido(jsonb)', true);
select pg_temp.fechar('api.encerrar_pedido(uuid)', true);
select pg_temp.fechar('api.aprovacoes()', true);
select pg_temp.fechar('erp.ateste_pedido(uuid)', true);
-- o ateste lê a alçada e o pedido sem o RLS de quem atesta (pode não ver o pedido), só para quem vê o título
alter function erp.ateste_pedido(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp.ateste_pedido(uuid)', 'erp_conferencia');
-- a conta do lançado e a guarda do pedido leem as notas e os títulos sem o RLS de quem chama (S-155)
alter function erp._pedido_lancado_total(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp._pedido_lancado_total(uuid)', 'erp_conferencia');
alter function erp.pedido_lancado(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp.pedido_lancado(uuid)', 'erp_conferencia');
alter function erp.tg_pedido_guarda() security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp.tg_pedido_guarda()', 'erp_conferencia');
-- a lista de aprovação continua só do authenticated, como antes da recriação
revoke execute on function api.aprovacoes() from erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_conferencia', 'erp', 'create') then raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.ateste_pedido(uuid)'::regprocedure) <> 'erp_conferencia'
     or not (select prosecdef from pg_proc where oid = 'erp.ateste_pedido(uuid)'::regprocedure) then
    raise exception 'Conferência: dono do ateste'; end if;
  if exists (select 1 from pg_proc where oid in ('erp._pedido_lancado_total(uuid)'::regprocedure, 'erp.pedido_lancado(uuid)'::regprocedure,
                                                  'erp.tg_pedido_guarda()'::regprocedure)
                and (pg_get_userbyid(proowner) <> 'erp_conferencia' or not prosecdef)) then
    raise exception 'Conferência: dono da conta do lançado ou da guarda do pedido'; end if;
end $$;
revoke erp_conferencia from current_user;
commit;

-- Depois do commit (todas devem dar true)
select has_function_privilege('authenticated', 'api.pedidos()', 'EXECUTE') as lista,
       has_function_privilege('authenticated', 'api.salvar_pedido(jsonb)', 'EXECUTE') as salvar,
       has_function_privilege('authenticated', 'api.aprovacoes()', 'EXECUTE') as para_aprovar,
       not has_function_privilege('anon', 'api.salvar_pedido(jsonb)', 'EXECUTE') as fora_do_anonimo;

-- Para desfazer: drop function api.pedidos(), api.pedido(uuid), api.salvar_pedido(jsonb), api.encerrar_pedido(uuid),
-- erp.pedido_estado(erp.compromissos), erp.pedido_lancado(uuid), erp._pedido_lancado_total(uuid); recriar api.aprovacoes, api.decidir e
-- erp._simular_decisao com as versões de antes (a lista de Para aprovar volta sem o pedido e sem o ateste) e depois
-- drop function erp.ateste_pedido(uuid). A guarda do pedido (erp.tg_pedido_guarda) volta à da parte 1, sem a trava do
-- cancelado com nota, dona postgres e sem security definer.
