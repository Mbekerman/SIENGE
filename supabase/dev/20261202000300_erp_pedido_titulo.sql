-- bkm_dev, 2/dez/2026: pedido de compra, parte 3, o título do pedido, o ateste de recebimento e a dispensa (migration
-- 20261202000300). Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration (a função
-- recriada confere antes que a versão no banco é a esperada). O script só se dá os papéis donos das funções novas (sem herdar,
-- só set) durante a transação e o tira antes do commit.
begin;
grant erp_situacao, erp_conferencia to current_user with inherit false, set true;

-- Pedido de compra, parte 3: o título do pedido, o ateste de recebimento e a dispensa (plano aprovado pelo Moises em
-- 2/12/2026, "Ok": "Títulos provenientes de pedidos de compras aprovados devem puxar todas informações dele. Quero poder
-- definir [...] alçadas para as quais os títulos nao precisem de aprovação se provenientes de pedido de compra pré
-- aprovado").
--
-- 1. O título do pedido puxa tudo: api.pedido_para_titulo devolve o que a tela precisa para preencher o título
--    (empresa, fornecedor, rateio, forma de pagamento, parcelas, quanto já foi lançado e o saldo). A forma "cadastro"
--    de api.lancar_titulo já põe nas parcelas o PIX fixo ou a TED do pedido. Vários títulos por pedido, cada um
--    descontando do saldo.
-- 2. A dispensa. O título do pedido aprovado não passa de novo pelas faixas de aprovação quando TUDO vale:
--    - é o título do fornecedor do pedido (imposto e caução seguem o caminho deles) e o pedido está ativo e aprovado
--      na versão atual;
--    - nenhuma natureza do PJ (o PJ nunca dispensa; o título do PJ já vai à alçada do PJ antes daqui);
--    - toda linha do rateio do título está no rateio do pedido (núcleo, centro, divisão, subnível e natureza; o
--      percentual pode mudar, como na conta recorrente), e nenhuma linha sem centro;
--    - a foto da versão aprovada do pedido dispensa em todas as alçadas, e a regra de HOJE para cada linha do título
--      também dispensa na mesma faixa (a reclassificação muda a natureza do pedido sem mudar a foto; revisão de
--      segurança do #160);
--    - o saldo, por linha do rateio (S-154): em cada linha do pedido que o título usa, os títulos do pedido não
--      cancelados, este incluído, não passam do que o pedido pôs nela, com a tolerância de
--      erp.regra_alcada_pagamento.pedido_tolerancia_pct (começa em zero; configuração de dinheiro);
--    - a nota tem o arquivo anexado;
--    - a forma de pagamento de cada parcela é a aprovada no pedido (o mesmo PIX, a mesma TED, ou boleto e PIX copia e
--      cola quando o pedido diz "vem com cada cobrança"); depois da dispensa, a forma só muda na revisão (S-153);
--    - a conferência do recebedor não acusa nada (chave de outra pessoa, boleto ou copia e cola sem o fornecedor como
--      recebedor, tomador diferente): a conferência do boleto e do PIX roda sempre, com ou sem dispensa;
--    - o título não voltou de revisão (o reenvio segue as faixas).
--    Falhando qualquer uma, o título segue as faixas de hoje, como qualquer título (a regra mais exigente vence).
-- 3. O ateste de recebimento: a dispensa não é aprovação nenhuma. O título dispensado tem, em cada centro do rateio,
--    uma alçada só, com uma vaga: quem pediu a compra (quem lançou o pedido), ou o gestor do centro quando quem pediu é
--    quem lançou o título. O voto dessa vaga é o ateste "recebi" (erp.decidir_titulo, como qualquer voto; recusar
--    exige justificativa e cancela o título). Quem lançou o título nunca atesta (regra de sempre); vaga sem gente
--    qualificada vai ao master, com o motivo.
-- 4. A decisão sai no fim da transação (erp.tg_pedido_dispensa), porque api.lancar_titulo grava as parcelas e liga a
--    nota depois de confirmar o título. Até lá o título do pedido fica sem alçada só dentro da própria transação.
-- O acumulado do mês pelas parcelas (o título conta só o que passa do pedido) já vem da parte 1: as previsões do pedido
-- contam no acumulado pelo saldo, e a nota do pedido consome as previsões dele.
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
-- 1. A tolerância da nota acima do pedido (configuração de dinheiro, na regra da alçada)
-- ---------------------------------------------------------------------------------------------
alter table erp.regra_alcada_pagamento
  add column pedido_tolerancia_pct numeric(5,2) not null default 0 check (pedido_tolerancia_pct between 0 and 100);
comment on column erp.regra_alcada_pagamento.pedido_tolerancia_pct is
  'Título de pedido aprovado: as notas do pedido podem passar do valor dele até este % e continuar dispensadas';

-- ---------------------------------------------------------------------------------------------
-- 2. As condições da dispensa
-- ---------------------------------------------------------------------------------------------
-- Devolve o motivo de o título NÃO ser dispensado, ou nulo quando é. p_completo falso deixa de fora o que só existe no
-- fim do lançamento (parcelas, forma, recebedor e o anexo); a decisão de verdade é com p_completo verdadeiro.
create function erp._pedido_dispensa(t erp.titulos, p_completo boolean) returns text language plpgsql as $$
declare c erp.compromissos; v_faixa numeric; v_outros numeric; v_tol numeric; l record; g record;
begin
  if t.compromisso_id is null or t.tipo <> 'fornecedor' or t.sentido <> 'pagar' then return 'Não é título de fornecedor de pedido'; end if;
  select * into c from erp.compromissos where id = t.compromisso_id;
  if c.tipo is distinct from 'pedido' then return 'Não é título de pedido'; end if;
  if c.situacao <> 'ativo' or not erp.compromisso_aprovado(c.id) then return 'O pedido não está ativo e aprovado'; end if;
  if c.pessoa_id is distinct from t.pessoa_id then return 'O título é de outro fornecedor'; end if;
  if exists (select 1 from erp.titulo_revisoes r where r.titulo_id = t.id) then return 'O título voltou de revisão'; end if;
  if exists (select 1 from erp.titulo_rateios tr where tr.titulo_id = t.id and erp.natureza_restrita(tr.natureza_id)) then
    return 'O PJ nunca dispensa';
  end if;
  if not exists (select 1 from erp.titulo_rateios tr where tr.titulo_id = t.id)
     or exists (select 1 from erp.titulo_rateios tr where tr.titulo_id = t.id
                 and (tr.centro_custo_id is null
                      or not exists (select 1 from erp.compromisso_rateios cr
                                      where cr.compromisso_id = c.id
                                        and cr.nucleo_economico_id is not distinct from tr.nucleo_economico_id
                                        and cr.centro_custo_id = tr.centro_custo_id
                                        and cr.divisao_id is not distinct from tr.divisao_id
                                        and cr.subdivisao_id is not distinct from tr.subdivisao_id
                                        and cr.natureza_id = tr.natureza_id))) then
    return 'O rateio do título não é o do pedido';
  end if;
  -- a foto da versão aprovada dispensa em todas as alçadas
  if not exists (select 1 from erp.pedido_alcadas a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao)
     or exists (select 1 from erp.pedido_alcadas a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao and not a.dispensa_titulo) then
    return 'A aprovação do pedido não dispensa o título';
  end if;
  -- e a regra de hoje para cada linha do título também (a natureza pode ter sido reclassificada depois da foto)
  for l in select distinct tr.centro_custo_id, coalesce(tr.subdivisao_id, tr.divisao_id) as div, tr.natureza_id
             from erp.titulo_rateios tr where tr.titulo_id = t.id loop
    select * into g from erp._pedido_regra(l.centro_custo_id, l.div, l.natureza_id);
    -- o valor que escolheu a faixa na alçada da mesma regra (sem ela, a regra mudou de escopo: o maior da foto)
    v_faixa := coalesce((select a.valor_faixa from erp.pedido_alcadas a
                          where a.compromisso_id = c.id and a.versao = c.aprovacao_versao and a.origem = 'pedido'
                            and a.centro_custo_id is not distinct from g.centro_custo_id and a.divisao_id is not distinct from g.divisao_id
                            and a.natureza_id is not distinct from g.natureza_id),
                        (select max(a.valor_faixa) from erp.pedido_alcadas a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao));
    if not g.achou or not coalesce((select a.dispensa_titulo from erp.alcadas_pedido a
                                     where a.centro_custo_id is not distinct from g.centro_custo_id
                                       and a.divisao_id is not distinct from g.divisao_id
                                       and a.natureza_id is not distinct from g.natureza_id
                                       and (a.ate is null or v_faixa <= a.ate)
                                     order by a.ate nulls last limit 1), false) then
      return 'A regra de hoje não dispensa o título';
    end if;
  end loop;
  -- o saldo do pedido por linha do rateio (S-154), com a tolerância: em cada linha do pedido que o título usa, o que os
  -- títulos do pedido não cancelados (este incluído) põem nela não passa do que o pedido pôs nela
  v_tol := coalesce((select pedido_tolerancia_pct from erp.regra_alcada_pagamento), 0);
  for l in select cr.nucleo_economico_id, cr.centro_custo_id, cr.divisao_id, cr.subdivisao_id, cr.natureza_id, sum(cr.percentual) as pct
             from erp.compromisso_rateios cr where cr.compromisso_id = c.id
            group by 1, 2, 3, 4, 5 loop
    if not exists (select 1 from erp.titulo_rateios tr where tr.titulo_id = t.id
                    and tr.nucleo_economico_id is not distinct from l.nucleo_economico_id
                    and tr.centro_custo_id is not distinct from l.centro_custo_id and tr.divisao_id is not distinct from l.divisao_id
                    and tr.subdivisao_id is not distinct from l.subdivisao_id and tr.natureza_id = l.natureza_id) then
      continue;
    end if;
    select coalesce(sum(coalesce(d.valor_bruto, x.valor) * tr.percentual / 100), 0) into v_outros
      from erp.titulos x join erp.titulo_rateios tr on tr.titulo_id = x.id
      left join erp.documentos_fiscais d on d.id = x.documento_id
     where x.compromisso_id = c.id and x.tipo = 'fornecedor' and x.situacao <> 'cancelado'
       and tr.nucleo_economico_id is not distinct from l.nucleo_economico_id
       and tr.centro_custo_id is not distinct from l.centro_custo_id and tr.divisao_id is not distinct from l.divisao_id
       and tr.subdivisao_id is not distinct from l.subdivisao_id and tr.natureza_id = l.natureza_id;
    if round(v_outros, 2) > round(c.valor_total * l.pct / 100 * (1 + v_tol / 100), 2) then
      return 'A nota passa do saldo do pedido';
    end if;
  end loop;
  if not p_completo then return null; end if;
  if t.documento_id is null or not exists (select 1 from erp.anexos x where x.documento_id = t.documento_id) then
    return 'A nota não tem o arquivo anexado';
  end if;
  if not exists (select 1 from erp.parcelas p where p.titulo_id = t.id)
     or exists (select 1 from erp.parcelas p left join erp.parcela_pagamentos g2 on g2.titulo_id = p.titulo_id and g2.numero = p.numero
                 where p.titulo_id = t.id and (g2.titulo_id is null or not coalesce(erp._cadastro_aceita(g2, c.id), false))) then
    return 'A forma de pagamento não é a aprovada no pedido';
  end if;
  if cardinality(erp.recebedor_divergente(t.id)) > 0 then return 'A conferência do recebedor acusou divergência'; end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. As faixas de hoje (o mesmo corpo de antes, separado para a decisão do fim da transação)
-- ---------------------------------------------------------------------------------------------
create function erp._alcada_faixas(t erp.titulos) returns void language plpgsql as $$
declare cc record; dv record; f erp.alcadas_pagamento; v_centro boolean; v_sem numeric;
begin
  -- a nota do mês da conta recorrente aprovada: só o rito da conta (Moises, 23/11/2026)
  if erp._rito_da_conta(t) then return; end if;
  for cc in select distinct tr.centro_custo_id from erp.titulo_rateios tr
            where tr.titulo_id = t.id and tr.centro_custo_id is not null order by tr.centro_custo_id loop
    -- a alçada da divisão com faixas próprias; a faixa diz se a linha passa também pelo centro
    v_centro := false;
    for dv in select distinct tr.divisao_id from erp.titulo_rateios tr
               where tr.titulo_id = t.id and tr.centro_custo_id = cc.centro_custo_id
                 and exists (select 1 from erp.alcadas_pagamento ap where ap.divisao_id = tr.divisao_id)
               order by tr.divisao_id loop
      f := erp._fixar_alcada(t, cc.centro_custo_id, dv.divisao_id);
      v_centro := v_centro or f.passa_pelo_centro;
    end loop;
    -- a alçada do centro: as linhas sem divisão com faixas próprias, ou a faixa da divisão que
    -- manda passar pelo centro. Centro sem gestor e sem faixas próprias também entra, pelas faixas
    -- gerais: a vaga sem gente vai ao master (nada é aprovado sem aprovador, Moises, 18/11/2026)
    if v_centro
       or exists (select 1 from erp.titulo_rateios tr
                   where tr.titulo_id = t.id and tr.centro_custo_id = cc.centro_custo_id
                     and not exists (select 1 from erp.alcadas_pagamento ap where ap.divisao_id = tr.divisao_id)) then
      perform erp._fixar_alcada(t, cc.centro_custo_id, null);
    end if;
  end loop;
  -- a parte sem centro (natureza de movimentação, como 10.01 Bens da empresa): AO + AF, ou a AD
  -- sozinha, em qualquer valor (Moises, 18/11/2026)
  select round(sum(t.valor * tr.percentual / 100), 2) into v_sem from erp.titulo_rateios tr
   where tr.titulo_id = t.id and tr.centro_custo_id is null;
  if v_sem is not null then perform erp._fixar_alcada_sem_centro(t, array['AF','AO'], 'AD', v_sem); end if;
end $$;

select pg_temp.recriar('erp._definir_alcada(uuid)', '172371b8e8c24d633a80a4003fa7e9c6',
$def$create or replace function erp._definir_alcada(p_titulo uuid) returns void language plpgsql as $$
declare t erp.titulos;
begin
  select * into t from erp.titulos where id = p_titulo;
  if t.sentido <> 'pagar' then return; end if;
  -- título com linha PJ: uma alçada só, a do PJ (o master ou um designado; Moises, 18/11/2026)
  if erp.titulo_pj(t.id) then perform erp._fixar_alcada_sem_centro(t, array['PJ'], null, t.valor); return; end if;
  -- imposto: a AF aprova; societário: a AD (Moises, 18/11/2026). Uma alçada sem centro, sem faixa.
  if t.tipo = 'imposto' then perform erp._fixar_alcada_sem_centro(t, array['AF'], null, t.valor); return; end if;
  if t.tipo = 'societario' then perform erp._fixar_alcada_sem_centro(t, array['AD'], null, t.valor); return; end if;
  -- dois títulos do mesmo centro confirmados ao mesmo tempo se enxergam (S-060): trava os
  -- centros do rateio, sempre na mesma ordem, até o fim da transação
  perform 1 from erp.centros_custo c
   where c.id in (select tr.centro_custo_id from erp.titulo_rateios tr where tr.titulo_id = t.id)
   order by c.id for update;
  perform erp._cobrir_adiantamento(t);
  -- o título do pedido aprovado que pode ser dispensado: a decisão sai no fim da transação, com as parcelas e a nota
  -- (erp.tg_pedido_dispensa; parte 3 do pedido de compra, 2/12/2026)
  if erp._pedido_dispensa(t, false) is null then return; end if;
  perform erp._alcada_faixas(t);
end $$;$def$);

-- ---------------------------------------------------------------------------------------------
-- 4. A decisão no fim da transação e o ateste de recebimento
-- ---------------------------------------------------------------------------------------------
create function erp.tg_pedido_dispensa() returns trigger language plpgsql as $$
declare t erp.titulos; c erp.compromissos; cc record; v_fases text[]; v_falta text[]; v_valor numeric;
begin
  select * into t from erp.titulos where id = new.id;
  if t.situacao is distinct from 'aberto' or t.sentido <> 'pagar' or t.tipo <> 'fornecedor' or t.compromisso_id is null then return null; end if;
  -- já tem alçada nesta rodada: as faixas decidiram na confirmação
  if exists (select 1 from erp.titulo_alcadas a where a.titulo_id = t.id and a.rodada = t.rodada) then return null; end if;
  -- o saldo: dois títulos do pedido confirmados juntos não passam os dois pela dispensa
  select * into c from erp.compromissos where id = t.compromisso_id for update;
  perform 1 from erp.centros_custo x
   where x.id in (select tr.centro_custo_id from erp.titulo_rateios tr where tr.titulo_id = t.id)
   order by x.id for update;
  if erp._pedido_dispensa(t, true) is not null then
    perform erp._alcada_faixas(t);
    return null;
  end if;
  -- dispensado: em cada centro, só o ateste de quem pediu a compra (ou do gestor, se quem pediu lançou o título)
  v_fases := case when c.criado_por is distinct from t.criado_por and erp._ocupa_vaga('P:' || c.criado_por, null, c.criado_por)
                  then array['P:' || c.criado_por] else array['AREA'] end;
  for cc in select distinct tr.centro_custo_id from erp.titulo_rateios tr where tr.titulo_id = t.id order by 1 loop
    select round(coalesce(sum(t.valor * tr.percentual / 100 - erp.cobertura(tr.id)), 0), 2) into v_valor
      from erp.titulo_rateios tr where tr.titulo_id = t.id and tr.centro_custo_id = cc.centro_custo_id;
    v_falta := erp._vagas_sem_gente(v_fases, cc.centro_custo_id, t.criado_por);
    insert into erp.titulo_alcadas (titulo_id, rodada, centro_custo_id, divisao_id, fases, paralelo, valor_no_centro, acumulado, titulos,
                                    alcada_id, falta_aprovadores, vagas_sem_gente, compromisso_id)
    values (t.id, t.rodada, cc.centro_custo_id, null, v_fases, false, v_valor, v_valor, array[t.id], null,
            cardinality(v_falta) > 0, v_falta, c.id);
    if cardinality(v_falta) > 0 then
      perform erp.registrar_evento('alcada_falta_aprovadores', 'titulos', t.id::text, null, cc.centro_custo_id,
        jsonb_build_object('titulo_id', t.id, 'rodada', t.rodada, 'fases', v_fases, 'vagas_sem_gente', v_falta,
                           'valor_no_centro', v_valor, 'valor', t.valor, 'compromisso_id', c.id,
                           'motivo', 'Ninguém para atestar o recebimento: o título vai ao master'));
    end if;
  end loop;
  return null;
end $$;
create constraint trigger t_pedido_dispensa after update of rodada, situacao on erp.titulos
  deferrable initially deferred for each row
  when (new.compromisso_id is not null and new.sentido = 'pagar' and new.tipo = 'fornecedor' and new.situacao = 'aberto')
  execute function erp.tg_pedido_dispensa();

-- A forma de pagamento do título dispensado não muda depois da dispensa (S-153, revisão de segurança do #161): o
-- gatilho de sempre deixa quem lançou trocar a forma até o primeiro voto da rodada, e aqui o único voto é o ateste. Só
-- na revisão (o reenvio segue as faixas, porque a dispensa exige título sem revisão).
create function erp.tg_parcela_dispensa() returns trigger language plpgsql as $$
declare v_id uuid := case when tg_op = 'DELETE' then old.titulo_id else new.titulo_id end;
begin
  if exists (select 1 from erp.titulos t join erp.titulo_alcadas a on a.titulo_id = t.id and a.rodada = t.rodada
               join erp.compromissos c on c.id = a.compromisso_id
              where t.id = v_id and a.alcada_id is null and c.tipo = 'pedido')
     and not erp.em_revisao(v_id) then
    raise exception 'A forma de pagamento do título dispensado pelo pedido não muda (peça a revisão do título)';
  end if;
  return coalesce(new, old);
end $$;
create trigger t_parcela_dispensa before insert or update or delete on erp.parcela_pagamentos
  for each row execute function erp.tg_parcela_dispensa();

-- ---------------------------------------------------------------------------------------------
-- 5. O que a tela do título puxa do pedido (só o que a pessoa já vê: invoker)
-- ---------------------------------------------------------------------------------------------
create function api.pedido_para_titulo(p_pedido uuid) returns jsonb
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'id', c.id, 'numero', c.numero, 'empresa', c.empresa_id, 'fornecedor', c.pessoa_id, 'descricao', c.descricao,
    'valor', c.valor_total, 'aprovado', exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao),
    'dispensa', coalesce((select bool_and(a.dispensa_titulo) from erp.pedido_alcadas a
                           where a.compromisso_id = c.id and a.versao = c.aprovacao_versao), false),
    'lancado', x.lancado, 'saldo', c.valor_total - x.lancado,
    'rateio', coalesce((select jsonb_agg(jsonb_build_object('nucleo', r.nucleo_economico_id, 'centro', r.centro_custo_id,
                                                            'divisao', r.divisao_id, 'subdivisao', r.subdivisao_id,
                                                            'natureza', r.natureza_id, 'percentual', r.percentual)
                                         order by r.percentual desc)
                          from erp.compromisso_rateios r where r.compromisso_id = c.id), '[]'::jsonb),
    'forma', (select g.modo from erp.compromisso_pagamentos g where g.compromisso_id = c.id),
    'parcelas', coalesce((select jsonb_agg(jsonb_build_object('numero', p.numero, 'data', p.data_prevista, 'valor', p.valor)
                                           order by p.numero)
                            from erp.pedido_parcelas p where p.compromisso_id = c.id), '[]'::jsonb))
    from erp.compromissos c
    cross join lateral (select coalesce((select sum(d.valor_bruto) from erp.documentos_fiscais d
                                          where d.compromisso_id = c.id and d.situacao = 'lancado'), 0)
                             + coalesce((select sum(t.valor) from erp.titulos t
                                          where t.compromisso_id = c.id and t.documento_id is null and t.tipo = 'fornecedor'
                                            and t.situacao <> 'cancelado'), 0) as lancado) x
   where c.id = p_pedido and c.tipo = 'pedido' $$;

-- ---------------------------------------------------------------------------------------------
-- 6. Segurança: quem executa e de quem são as funções
-- ---------------------------------------------------------------------------------------------
select pg_temp.fechar('erp._pedido_dispensa(erp.titulos, boolean)', false);
select pg_temp.fechar('erp._alcada_faixas(erp.titulos)', false);
select pg_temp.fechar('erp.tg_pedido_dispensa()', false);
select pg_temp.fechar('erp.tg_parcela_dispensa()', false);
select pg_temp.fechar('api.pedido_para_titulo(uuid)', true);
-- a decisão grava a alçada do título: definer do erp_situacao, só o banco a chama (gatilho)
revoke execute on function erp.tg_pedido_dispensa() from erp_sistema, erp_conferencia, erp_reclassificacao, erp_acesso, erp_config;
alter function erp.tg_pedido_dispensa() security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp.tg_pedido_dispensa()', 'erp_situacao');
-- a trava da forma lê o título, a alçada e o pedido sem o RLS de quem grava (que podia não enxergar o pedido)
alter function erp.tg_parcela_dispensa() security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp.tg_parcela_dispensa()', 'erp_conferencia');

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_situacao', 'erp', 'create') or has_schema_privilege('erp_conferencia', 'erp', 'create') then raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.tg_pedido_dispensa()'::regprocedure) <> 'erp_situacao'
     or not (select prosecdef from pg_proc where oid = 'erp.tg_pedido_dispensa()'::regprocedure) then
    raise exception 'Conferência: dono da decisão'; end if;
  if not exists (select 1 from pg_trigger where tgname = 't_pedido_dispensa' and tgrelid = 'erp.titulos'::regclass and tgdeferrable) then
    raise exception 'Conferência: gatilho da dispensa'; end if;
end $$;
revoke erp_situacao, erp_conferencia from current_user;
commit;

-- Depois do commit (todas devem dar true)
select not has_function_privilege('authenticated', 'erp.tg_pedido_dispensa()', 'EXECUTE') as decisao_fora_da_api,
       not has_function_privilege('authenticated', 'erp._pedido_dispensa(erp.titulos,boolean)', 'EXECUTE') as condicoes_fora_da_api,
       has_function_privilege('authenticated', 'api.pedido_para_titulo(uuid)', 'EXECUTE') as tela_le_o_pedido,
       (select pedido_tolerancia_pct = 0 from erp.regra_alcada_pagamento) as tolerancia_zero;

-- Para desfazer (antes de lançar título de pedido): drop trigger t_pedido_dispensa on erp.titulos; recriar
-- erp._definir_alcada com a versão da migration 20261124002000; drop function erp.tg_pedido_dispensa(),
-- erp._alcada_faixas(erp.titulos), erp._pedido_dispensa(erp.titulos, boolean), api.pedido_para_titulo(uuid);
-- alter table erp.regra_alcada_pagamento drop column pedido_tolerancia_pct.
