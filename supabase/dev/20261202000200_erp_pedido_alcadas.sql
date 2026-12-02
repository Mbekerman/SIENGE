-- bkm_dev, 2/dez/2026: pedido de compra, parte 2, as alçadas do pedido por divisão e natureza (migration 20261202000200).
-- Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration (as funções recriadas
-- conferem antes que a versão no banco é a esperada). O script só se dá os papéis donos das funções (sem herdar, só set)
-- durante a transação e os tira antes do commit.
begin;
grant erp_conferencia, erp_situacao, erp_eventos to current_user with inherit false, set true;

-- Pedido de compra, parte 2: as alçadas do pedido por divisão e natureza (Moises, 2/12/2026: "Quero poder definir por
-- centro de custos e/ou natureza para o qual alçadas para as quais os títulos nao precisem de aprovação se provenientes
-- de pedido de compra pré aprovado. Quero definir os aprovadores individualmente pra cada um desses centros de
-- custos/natureza. Na verdade quero poder definir isso por divisão do centro de custos."; plano aprovado, "Ok").
--
-- 1. As faixas do pedido (erp.alcadas_pedido): no geral, num centro ou em qualquer nível de divisão do centro, para
--    todas as naturezas ou só para uma natureza (e as de baixo dela). Cada faixa tem o "até", as vagas de aprovação (as
--    mesmas da alçada de pagamento: AREA, DIRETOR_AREA, AF, AO, AO_CENTRO, AD ou uma pessoa pelo nome, 'P:' e o id),
--    em sequência ou em paralelo, e a marca "título dispensado": o título que vier deste pedido aprovado nesta faixa
--    não passa de novo pela aprovação (as condições da dispensa entram na parte 3).
--    É configuração de dinheiro: muda só pelo pedido de mudança (erp.pedir_mudanca_config, sempre com aprovação) ou
--    pelo master, e toda mudança vira evento de alçada.
-- 2. Qual regra vale para cada linha do rateio: a do nível mais próximo, subindo da divisão da linha até o centro e daí
--    às faixas gerais; em cada nível, a da natureza da linha (ou da mais próxima acima dela) antes da regra de todas as
--    naturezas. O primeiro nível que tem regra decide. Sem nenhuma regra do pedido, valem as faixas de pagamento de hoje
--    (as do título: a divisão com faixas próprias, o centro, as gerais), sem dispensa.
-- 3. Cada regra diferente do pedido é uma alçada própria, e o pedido só se aprova quando todas aprovam (a mais exigente
--    vence porque nenhuma é pulada). O valor que escolhe a faixa é o maior entre o valor inteiro do pedido (dividir no
--    rateio não baixa a faixa, como no título, S-098) e a soma dos pedidos ativos do mesmo fornecedor no mesmo escopo
--    (centro e divisão da regra) lançados nos últimos 30 dias, contra o fracionamento.
-- 4. Linha sem centro (natureza de movimentação): AF + AO, ou a AD sozinha, como no título. Pedido com natureza do PJ:
--    uma alçada só, a do PJ (o master ou um designado), nunca com dispensa.
-- 5. A foto: as alçadas de cada versão do pedido ficam gravadas (erp.pedido_alcadas) quando o pedido fica completo, com
--    as vagas, a faixa, os valores e a marca da dispensa daquele momento. Mudar a regra depois não mexe no pedido já
--    lançado; a versão nova do pedido pega a regra do dia.
-- 6. A decisão continua em erp.decidir_compromisso: para o pedido, cada pessoa aprova a vaga da vez numa alçada (em
--    paralelo, qualquer vaga pendente que ocupa), uma vaga por pessoa em cada alçada; quem lançou ou alterou não
--    aprova; o master aprova tudo de uma vez; recusar exige justificativa e vale para a versão inteira. Vaga sem gente
--    qualificada vai ao master, com o motivo. O rito provisório da parte 1 (gestor de cada centro e AF ou AD) sai.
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
create function pg_temp.auditar(p_tabela text, p_chave text) returns void language plpgsql as $$
begin
  execute format('grant trigger on erp.%I to erp_conferencia', p_tabela);
  set local role erp_conferencia;
  execute format('create trigger %I after insert or update or delete on erp.%I for each row execute function erp.tg_auditoria(%L)',
                 't_aud_' || p_tabela, p_tabela, p_chave);
  reset role;
  execute format('revoke trigger on erp.%I from erp_conferencia', p_tabela);
end $$;
create function pg_temp.tabela(t text) returns void language plpgsql as $$
begin
  execute format('revoke all on erp.%I from public', t);
  if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke all on erp.%I from anon', t); end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke all on erp.%I from service_role', t); end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then execute format('revoke all on erp.%I from authenticated', t); end if;
  execute format('alter table erp.%I enable row level security', t);
  execute format('alter table erp.%I force row level security', t);
  execute format('create policy sistema on erp.%I using (erp.sistema()) with check (erp.sistema())', t);
  execute format('create policy conferencia on erp.%I for select to erp_conferencia using (true)', t);
  execute format('create policy operacao on erp.%I to erp_situacao, erp_reclassificacao, erp_acesso using (true) with check (true)', t);
  execute format('create trigger t_nao_trunca before truncate on erp.%I for each statement execute function erp.tg_recusa_truncate()', t);
  execute format('grant select, insert, update, delete on erp.%I to erp_sistema, erp_situacao, erp_reclassificacao, erp_acesso', t);
  execute format('grant select on erp.%I to erp_conferencia', t);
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
-- 1. As faixas do pedido (configuração de dinheiro)
-- ---------------------------------------------------------------------------------------------
create table erp.alcadas_pedido (
  id              uuid primary key default gen_random_uuid(),
  centro_custo_id uuid references erp.centros_custo,          -- nulo: as faixas gerais
  divisao_id      uuid,                                        -- qualquer nível da divisão; nulo: o centro inteiro
  natureza_id     uuid references erp.naturezas,              -- nulo: todas as naturezas
  ate             numeric(15,2) check (ate > 0),              -- o valor que escolhe a faixa até este; nulo = sem limite
  fases           text[] not null check (cardinality(fases) > 0),
  paralelo        boolean not null default false,
  dispensa_titulo boolean not null default false,             -- o título do pedido aprovado nesta faixa não volta à aprovação
  unique nulls not distinct (centro_custo_id, divisao_id, natureza_id, ate),
  foreign key (divisao_id, centro_custo_id) references erp.divisoes (id, centro_custo_id),
  check (divisao_id is null or centro_custo_id is not null)
);
comment on table erp.alcadas_pedido is 'Faixas de aprovação do pedido de compra por centro, divisão (qualquer nível) e natureza';
create trigger t_alcada_vagas before insert or update on erp.alcadas_pedido
  for each row execute function erp.tg_alcada_vagas();
create trigger t_so_admin before insert or update or delete on erp.alcadas_pedido
  for each row execute function erp.tg_so_admin();
-- o gatilho do evento é criado pelo dono da função (no bkm_dev o postgres não a executa)
grant trigger on erp.alcadas_pedido to erp_eventos;
set local role erp_eventos;
create trigger t_evento after insert or update or delete on erp.alcadas_pedido
  for each row execute function erp.tg_evento_config();
reset role;
revoke trigger on erp.alcadas_pedido from erp_eventos;
create trigger t_nao_trunca before truncate on erp.alcadas_pedido
  for each statement execute function erp.tg_recusa_truncate();
select pg_temp.auditar('alcadas_pedido', 'id');
-- RLS e privilégios: os mesmos da alçada de pagamento (todo membro lê; pela API grava só o master; o pedido de mudança
-- aprovado grava pelo erp_config)
revoke all on erp.alcadas_pedido from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke all on erp.alcadas_pedido from anon; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then revoke all on erp.alcadas_pedido from service_role; end if;
end $$;
alter table erp.alcadas_pedido enable row level security;
alter table erp.alcadas_pedido force row level security;
create policy sistema on erp.alcadas_pedido using (erp.sistema()) with check (erp.sistema());
create policy conferencia on erp.alcadas_pedido for select to erp_conferencia using (true);
create policy operacao on erp.alcadas_pedido to erp_situacao, erp_reclassificacao, erp_acesso using (true) with check (true);
create policy config on erp.alcadas_pedido to erp_config using (erp.agindo_como('erp_config')) with check (erp.agindo_como('erp_config'));
grant select, insert, update, delete on erp.alcadas_pedido to erp_sistema, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;
grant select on erp.alcadas_pedido to erp_conferencia;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    create policy perfil_le on erp.alcadas_pedido for select to authenticated using (erp.membro());
    create policy perfil_inclui on erp.alcadas_pedido for insert to authenticated with check (erp.sou_master());
    create policy perfil_altera on erp.alcadas_pedido for update to authenticated using (erp.sou_master()) with check (erp.sou_master());
    create policy perfil_apaga on erp.alcadas_pedido for delete to authenticated using (erp.sou_master());
    grant select, insert, update, delete on erp.alcadas_pedido to authenticated;
  end if;
end $$;

-- entra no pedido de mudança da configuração (sempre com aprovação: o modo "livre até" fica só nas faixas de pagamento)
-- gravada pelo sistema (a sessão da migration); o gatilho da tabela chama erp.sou_master, que no bkm_dev o postgres
-- não executa: o dono a libera só para esta gravação
create temp table _sou_master_dado (dado boolean) on commit drop;
insert into _sou_master_dado select not has_function_privilege(session_user, 'erp.sou_master()', 'EXECUTE');
grant select on _sou_master_dado to erp_conferencia;
set local role erp_conferencia;
do $$ begin
  if (select dado from _sou_master_dado) then execute format('grant execute on function erp.sou_master() to %I', session_user); end if;
end $$;
reset role;
insert into erp.regras_mudanca_config (tabela, rotulo) values ('alcadas_pedido', 'Alçada do pedido de compra');
set local role erp_conferencia;
do $$ begin
  if (select dado from _sou_master_dado) then execute format('revoke execute on function erp.sou_master() from %I', session_user); end if;
end $$;
reset role;
select pg_temp.recriar('erp._chave_config(text)'::regprocedure, '0356748b8e83096fd5824bffc910937b',
$def$create or replace function erp._chave_config(p_tabela text) returns text[] language sql immutable as $$
  select case p_tabela
    when 'naturezas_sistema' then '{chave}'::text[]
    when 'niveis_aprovacao' then '{codigo}'
    when 'alcadas_pagamento' then '{id}'
    when 'alcadas_reclassificacao' then '{id}'
    when 'regra_adiantamento' then '{id}'
    when 'regra_alcada_pagamento' then '{id}'
    when 'regras_ajuste' then '{campo,quem}'
    when 'contas_bancarias' then '{id}'
    when 'codigos_externos' then '{sistema,tabela,codigo}'
    when 'aprovadores_config' then '{tabela,user_id}'
    when 'regras_mudanca_config' then '{tabela}'
    when 'regras_notificacao' then '{id}'
    when 'tipos_evento' then '{codigo}'
    when 'sienge_centros' then '{nucleo_economico_id,centro_custo_id}'
    when 'sienge_contas' then '{natureza_id,centro_custo_id}'
    when 'sienge_parametros' then '{chave}'
    when 'alcadas_pedido' then '{id}'
  end $$$def$);
select pg_temp.recriar('erp.tg_so_admin()'::regprocedure, 'dbd0a51abd6809b5ba6df2c4d1eca1c4',
$def$create or replace function erp.tg_so_admin() returns trigger language plpgsql as $$
begin
  -- papéis de aprovação: também pelo pedido de acesso aprovado (erp_acesso, migration _erp_perfis)
  -- configuração de dinheiro: também pelo pedido de mudança aprovado (erp_config, migration _erp_config)
  if not (erp.agindo_como('erp_acesso') and tg_table_name in ('listas_financeiro', 'centro_aprovadores', 'usuarios'))
     and not (erp.agindo_como('erp_config') and tg_table_name in ('alcadas_pagamento', 'niveis_aprovacao', 'naturezas_sistema',
                                                       'contas_bancarias', 'codigos_externos', 'alcadas_pedido')) then
    perform erp.exigir_admin();
  end if;
  return coalesce(new, old);
end $$$def$);
select pg_temp.recriar('erp.tg_evento_config()'::regprocedure, '9a84258e53c4409ef767bcdcbadebc45',
$def$create or replace function erp.tg_evento_config() returns trigger language plpgsql
security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_tipo text; v_old jsonb; v_new jsonb;
begin
  if tg_table_name = 'codigos_externos' and erp.sistema() then return null; end if;   -- o adaptador do Sienge
  v_tipo := case
    when tg_table_name = 'contas_bancarias' then 'conta_bancaria_alterada'
    when tg_table_name in ('codigos_externos','sienge_centros','sienge_contas','sienge_parametros') then 'codigo_externo_alterado'
    when tg_table_name = 'naturezas_sistema' then 'natureza_sistema_alterada'
    when tg_table_name in ('aprovadores_config','regras_mudanca_config') then 'regra_config_alterada'
    else 'alcada_alterada' end;
  if tg_op <> 'INSERT' then v_old := to_jsonb(old); end if;
  if tg_op <> 'DELETE' then v_new := to_jsonb(new); end if;
  perform erp.registrar_evento(v_tipo, tg_table_name,
    (select string_agg(coalesce(v_new, v_old)->>k, '|') from unnest(erp._chave_config(tg_table_name)) k),
    null, case when tg_table_name in ('alcadas_pagamento','sienge_centros','sienge_contas','alcadas_pedido')
               then (coalesce(v_new, v_old)->>'centro_custo_id')::uuid end,
    jsonb_build_object('acao', lower(tg_op), 'antes', v_old, 'depois', v_new)
      || coalesce(erp._contexto_mudanca_config(tg_table_name), '{}'));
  return null;
end $$$def$);

-- ---------------------------------------------------------------------------------------------
-- 2. A foto das alçadas de cada versão do pedido e os votos
-- ---------------------------------------------------------------------------------------------
create table erp.pedido_alcadas (
  id                uuid primary key default gen_random_uuid(),
  compromisso_id    uuid not null references erp.compromissos,
  versao            int not null,
  centro_custo_id   uuid,                 -- o escopo da regra que valeu (nulo: geral ou linha sem centro)
  divisao_id        uuid,
  natureza_id       uuid,
  origem            text not null check (origem in ('pedido','pagamento','sem_centro','pj')),
  faixa_id          uuid,                 -- a faixa de erp.alcadas_pedido (origem pedido) ou de erp.alcadas_pagamento
  fases             text[] not null check (cardinality(fases) > 0),
  paralelo          boolean not null,
  basta             text,                 -- a vaga que decide sozinha (a AD na linha sem centro)
  dispensa_titulo   boolean not null,
  valor_parte       numeric(15,2) not null,   -- a parte do pedido nesta alçada
  valor_faixa       numeric(15,2) not null,   -- o valor que escolheu a faixa (o pedido inteiro ou os 30 dias)
  pedidos           uuid[] not null,          -- os pedidos somados na janela de 30 dias
  falta_aprovadores boolean not null default false,
  vagas_sem_gente   text[] not null default '{}',
  definida_em       timestamptz not null default clock_timestamp(),
  check (origem = 'pedido' or not dispensa_titulo)
);
create unique index pedido_alcadas_escopo on erp.pedido_alcadas
  (compromisso_id, versao, coalesce(centro_custo_id, '00000000-0000-0000-0000-000000000000'),
   coalesce(divisao_id, '00000000-0000-0000-0000-000000000000'), coalesce(natureza_id, '00000000-0000-0000-0000-000000000000'), origem);
create table erp.pedido_votos (
  alcada_id      uuid not null references erp.pedido_alcadas,
  compromisso_id uuid not null references erp.compromissos,
  versao         int not null,
  fase           int not null check (fase >= 1),
  lista          text not null,
  aprovado       boolean not null,
  justificativa  text,
  por            uuid not null references erp.usuarios,
  em             timestamptz not null default clock_timestamp(),
  primary key (alcada_id, fase),
  check (aprovado or length(trim(coalesce(justificativa, ''))) > 0)
);
create index on erp.pedido_votos (compromisso_id, versao);

-- só o banco grava (a fixação no fim da transação e a decisão); nada se muda nem se apaga
create function erp.tg_pedido_alcada_guarda() returns trigger language plpgsql as $$
begin
  if tg_op <> 'INSERT' then raise exception 'A aprovação do pedido não se muda nem se apaga'; end if;
  if not erp.agindo_como('erp_situacao') then raise exception 'O pedido só se aprova por erp.decidir_compromisso'; end if;
  return new;
end $$;
create trigger t_guarda before insert or update or delete on erp.pedido_alcadas
  for each row execute function erp.tg_pedido_alcada_guarda();
create trigger t_guarda before insert or update or delete on erp.pedido_votos
  for each row execute function erp.tg_pedido_alcada_guarda();

select pg_temp.tabela('pedido_alcadas');
select pg_temp.tabela('pedido_votos');
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    create policy perfil_le on erp.pedido_alcadas for select to authenticated using (erp.vejo_compromisso(compromisso_id));
    create policy perfil_le on erp.pedido_votos for select to authenticated using (erp.vejo_compromisso(compromisso_id));
    grant select on erp.pedido_alcadas, erp.pedido_votos to authenticated;
  end if;
end $$;
select pg_temp.auditar('pedido_alcadas', 'id');
select pg_temp.auditar('pedido_votos', 'alcada_id');

-- ---------------------------------------------------------------------------------------------
-- 3. Qual regra vale e a fixação das alçadas
-- ---------------------------------------------------------------------------------------------
-- A divisão e as de cima dela (a própria primeiro).
create function erp._divisoes_acima(p_div uuid) returns table (id uuid, passo int) language sql stable as $$
  with recursive g(id, mae_id, passo) as (
    select d.id, d.mae_id, 0 from erp.divisoes d where d.id = p_div
    union all select d.id, d.mae_id, g.passo + 1 from erp.divisoes d join g on d.id = g.mae_id where g.passo < 20)
  select g.id, g.passo from g $$;
-- A natureza e as de cima dela (a própria primeiro).
create function erp._naturezas_acima(p_nat uuid) returns table (id uuid, passo int) language sql stable as $$
  with recursive g(id, mae_id, passo) as (
    select n.id, n.mae_id, 0 from erp.naturezas n where n.id = p_nat
    union all select n.id, n.mae_id, g.passo + 1 from erp.naturezas n join g on n.id = g.mae_id where g.passo < 20)
  select g.id, g.passo from g $$;

-- A regra do pedido que vale para uma linha: o escopo (centro, divisão, natureza) das faixas que a decidem, ou nada
-- (sem regra do pedido em nenhum nível: valem as faixas de pagamento).
create function erp._pedido_regra(p_centro uuid, p_div uuid, p_nat uuid,
                                  out centro_custo_id uuid, out divisao_id uuid, out natureza_id uuid, out achou boolean)
language plpgsql stable as $$
declare n record;
begin
  achou := false;
  -- os níveis, do mais próximo ao geral: as divisões da linha, o centro, as faixas gerais
  for n in select x.c, x.d, x.ordem from (
             select p_centro as c, a.id as d, a.passo as ordem from erp._divisoes_acima(p_div) a where p_centro is not null
             union all select p_centro, null::uuid, 1000 where p_centro is not null
             union all select null::uuid, null::uuid, 2000) x order by x.ordem loop
    -- no nível: a natureza da linha (ou a mais próxima acima dela), senão a regra de todas as naturezas
    select n.c, n.d, k.nat, true into centro_custo_id, divisao_id, natureza_id, achou
      from (select a.id as nat, a.passo from erp._naturezas_acima(p_nat) a
            union all select null::uuid, 1000) k
     where exists (select 1 from erp.alcadas_pedido ap
                    where ap.centro_custo_id is not distinct from n.c and ap.divisao_id is not distinct from n.d
                      and ap.natureza_id is not distinct from k.nat)
     order by k.passo limit 1;
    if achou then return; end if;
  end loop;
  achou := false;
end $$;

-- O que o mesmo fornecedor tem em pedidos ativos ou já encerrados no escopo, lançados nos últimos 30 dias (com este
-- pedido; encerrar o primeiro não tira ele da soma do segundo).
create function erp._pedido_janela(c erp.compromissos, p_centro uuid, p_div uuid, out soma numeric, out pedidos uuid[])
language sql stable as $$
  select coalesce(round(sum(c2.valor_total * r2.percentual / 100), 2), 0), coalesce(array_agg(distinct c2.id), array[c.id])
    from erp.compromissos c2 join erp.compromisso_rateios r2 on r2.compromisso_id = c2.id
   where c2.tipo = 'pedido' and c2.situacao in ('ativo','encerrado') and c2.valor_total is not null
     and (c2.id = c.id or (c.pessoa_id is not null and c2.pessoa_id = c.pessoa_id and c2.criado_em >= now() - interval '30 days'))
     and (p_centro is null or r2.centro_custo_id = p_centro)
     and (p_div is null or p_div in (select a.id from erp._divisoes_acima(coalesce(r2.subdivisao_id, r2.divisao_id)) a)) $$;

-- Fixa as alçadas da versão atual do pedido completo (uma vez por versão). Chamada no fim da transação.
create function erp._pedido_fixar_alcadas(p_id uuid) returns void language plpgsql as $$
declare c erp.compromissos; r record; g record; f erp.alcadas_pagamento; fp erp.alcadas_pedido; v_falta text[];
        v_jan record; v_faixa numeric; v_pass boolean;
begin
  select * into c from erp.compromissos where id = p_id;
  if c.id is null or c.tipo <> 'pedido' or c.situacao <> 'ativo' or erp._pedido_falta(c.id) is not null then return; end if;
  if exists (select 1 from erp.pedido_alcadas a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao) then return; end if;
  -- S-152: dois pedidos do mesmo fornecedor gravados ao mesmo tempo se enxergam na janela de 30 dias (o segundo espera o
  -- primeiro terminar e a consulta seguinte já o vê)
  if c.pessoa_id is not null then perform pg_advisory_xact_lock(hashtext('erp.pedido_janela'), hashtext(c.pessoa_id::text)); end if;

  create temp table if not exists _pa (centro uuid, divisao uuid, natureza uuid, origem text, valor numeric) on commit drop;
  truncate _pa;
  -- pedido com natureza do PJ: uma alçada só, a do PJ (como no título; Moises, 18/11/2026)
  if exists (select 1 from erp.compromisso_rateios x where x.compromisso_id = c.id and erp.natureza_restrita(x.natureza_id)) then
    insert into _pa values (null, null, null, 'pj', c.valor_total);
  else
    for r in select rt.centro_custo_id, coalesce(rt.subdivisao_id, rt.divisao_id) as div, rt.divisao_id as div1, rt.natureza_id,
                    round(c.valor_total * rt.percentual / 100, 2) as valor
               from erp.compromisso_rateios rt where rt.compromisso_id = c.id loop
      if r.centro_custo_id is null then
        insert into _pa values (null, null, null, 'sem_centro', r.valor);
        continue;
      end if;
      select * into g from erp._pedido_regra(r.centro_custo_id, r.div, r.natureza_id);
      if g.achou then
        insert into _pa values (g.centro_custo_id, g.divisao_id, g.natureza_id, 'pedido', r.valor);
      else
        -- as faixas de pagamento de hoje: a divisão (primeiro nível) com faixas próprias, senão o centro
        insert into _pa values (r.centro_custo_id,
                                case when exists (select 1 from erp.alcadas_pagamento ap where ap.divisao_id = r.div1) then r.div1 end,
                                null, 'pagamento', r.valor);
      end if;
    end loop;
  end if;

  for g in select centro, divisao, natureza, origem, sum(valor) as valor from _pa
            group by 1, 2, 3, 4 order by origem, centro, divisao nulls first, natureza nulls first loop
    if g.origem = 'pj' then
      v_falta := erp._vagas_sem_gente(array['PJ'], null, c.criado_por);
      insert into erp.pedido_alcadas (compromisso_id, versao, origem, fases, paralelo, dispensa_titulo, valor_parte, valor_faixa,
                                      pedidos, falta_aprovadores, vagas_sem_gente)
      values (c.id, c.aprovacao_versao, 'pj', array['PJ'], true, false, g.valor, c.valor_total, array[c.id], cardinality(v_falta) > 0, v_falta);
    elsif g.origem = 'sem_centro' then
      -- AF + AO, ou a AD sozinha (Moises, 18/11/2026)
      v_falta := erp._vagas_sem_gente(array['AF','AO'], null, c.criado_por);
      if cardinality(v_falta) > 0 and cardinality(erp._vagas_sem_gente(array['AD'], null, c.criado_por)) = 0 then v_falta := '{}'; end if;
      insert into erp.pedido_alcadas (compromisso_id, versao, origem, fases, paralelo, basta, dispensa_titulo, valor_parte, valor_faixa,
                                      pedidos, falta_aprovadores, vagas_sem_gente)
      values (c.id, c.aprovacao_versao, 'sem_centro', array['AF','AO'], true, 'AD', false, g.valor, c.valor_total, array[c.id],
              cardinality(v_falta) > 0, v_falta);
    else
      -- o valor que escolhe a faixa: o pedido inteiro ou o que o fornecedor tem no escopo em 30 dias, o maior (S-098)
      select * into v_jan from erp._pedido_janela(c, g.centro, g.divisao);
      v_faixa := greatest(c.valor_total, v_jan.soma);
      if g.origem = 'pedido' then
        select a.* into fp from erp.alcadas_pedido a
         where a.centro_custo_id is not distinct from g.centro and a.divisao_id is not distinct from g.divisao
           and a.natureza_id is not distinct from g.natureza and (a.ate is null or v_faixa <= a.ate)
         order by a.ate nulls last limit 1;
        if fp.id is null then
          raise exception 'O pedido %: não há faixa de aprovação do pedido para R$ % (peça ao financeiro uma faixa sem limite)', c.numero,
            translate(to_char(v_faixa, 'FM999,999,999,990.00'), ',.', '.,');
        end if;
        v_falta := erp._vagas_sem_gente(fp.fases, g.centro, c.criado_por);
        insert into erp.pedido_alcadas (compromisso_id, versao, centro_custo_id, divisao_id, natureza_id, origem, faixa_id, fases, paralelo,
                                        dispensa_titulo, valor_parte, valor_faixa, pedidos, falta_aprovadores, vagas_sem_gente)
        values (c.id, c.aprovacao_versao, g.centro, g.divisao, g.natureza, 'pedido', fp.id, fp.fases, fp.paralelo,
                fp.dispensa_titulo, g.valor, v_faixa, v_jan.pedidos, cardinality(v_falta) > 0, v_falta);
      else
        f := erp._faixa_alcada(g.centro, g.divisao, v_faixa, c.valor_total);
        if f.id is null then raise exception 'Não há alçada de pagamento configurada para %', v_faixa; end if;
        v_falta := erp._vagas_sem_gente(f.fases, g.centro, c.criado_por);
        insert into erp.pedido_alcadas (compromisso_id, versao, centro_custo_id, divisao_id, origem, faixa_id, fases, paralelo,
                                        dispensa_titulo, valor_parte, valor_faixa, pedidos, falta_aprovadores, vagas_sem_gente)
        values (c.id, c.aprovacao_versao, g.centro, g.divisao, 'pagamento', f.id, f.fases, f.paralelo,
                false, g.valor, v_faixa, v_jan.pedidos, cardinality(v_falta) > 0, v_falta);
        -- a faixa da divisão que manda passar também pelo centro: a alçada do centro entra (se já não entrou)
        if g.divisao is not null and f.passa_pelo_centro
           and not exists (select 1 from _pa x where x.origem = 'pagamento' and x.centro = g.centro and x.divisao is null) then
          select * into v_jan from erp._pedido_janela(c, g.centro, null);
          v_faixa := greatest(c.valor_total, v_jan.soma);
          f := erp._faixa_alcada(g.centro, null, v_faixa, c.valor_total);
          if f.id is null then raise exception 'Não há alçada de pagamento configurada para %', v_faixa; end if;
          v_falta := erp._vagas_sem_gente(f.fases, g.centro, c.criado_por);
          insert into erp.pedido_alcadas (compromisso_id, versao, centro_custo_id, origem, faixa_id, fases, paralelo,
                                          dispensa_titulo, valor_parte, valor_faixa, pedidos, falta_aprovadores, vagas_sem_gente)
          values (c.id, c.aprovacao_versao, g.centro, 'pagamento', f.id, f.fases, f.paralelo,
                  false, g.valor, v_faixa, v_jan.pedidos, cardinality(v_falta) > 0, v_falta)
          on conflict do nothing;
        end if;
      end if;
    end if;
  end loop;
  -- vaga sem gente qualificada: o pedido vai ao master, com o motivo (nada sem aprovador; Moises, 18/11/2026)
  for g in select a.id, a.centro_custo_id, a.divisao_id, a.fases, a.vagas_sem_gente from erp.pedido_alcadas a
            where a.compromisso_id = c.id and a.versao = c.aprovacao_versao and a.falta_aprovadores loop
    perform erp.registrar_evento('alcada_falta_aprovadores', 'compromissos', c.id::text, null, g.centro_custo_id,
      jsonb_build_object('compromisso_id', c.id, 'pedido', c.numero, 'versao', c.aprovacao_versao, 'divisao_id', g.divisao_id,
                         'fases', g.fases, 'vagas_sem_gente', g.vagas_sem_gente,
                         'motivo', 'Faltam aprovadores qualificados: o pedido vai ao master'));
  end loop;
end $$;

-- A fase pendente de uma alçada do pedido (nula: aprovada).
create function erp._pedido_fase(a erp.pedido_alcadas) returns int language sql stable as $$
  select min(i) from generate_subscripts(a.fases, 1) i
   where not exists (select 1 from erp.pedido_votos v where v.alcada_id = a.id and v.fase = i and v.aprovado) $$;

-- A versão atual do pedido está aprovada: tem alçadas, nenhuma recusa e todas as vagas aprovadas.
create function erp._pedido_versao_aprovada(p_id uuid) returns boolean language sql stable as $$
  select exists (select 1 from erp.compromissos c join erp.pedido_alcadas a on a.compromisso_id = c.id and a.versao = c.aprovacao_versao
                  where c.id = p_id)
     and not exists (select 1 from erp.compromissos c join erp.pedido_votos v on v.compromisso_id = c.id and v.versao = c.aprovacao_versao
                      where c.id = p_id and not v.aprovado)
     and not exists (select 1 from erp.compromissos c join erp.pedido_alcadas a on a.compromisso_id = c.id and a.versao = c.aprovacao_versao
                      where c.id = p_id and erp._pedido_fase(a) is not null) $$;

-- ---------------------------------------------------------------------------------------------
-- 4. A decisão
-- ---------------------------------------------------------------------------------------------
create function erp._decidir_pedido(p_id uuid, p_aprovar boolean, p_justificativa text) returns text language plpgsql as $$
declare c erp.compromissos; a erp.pedido_alcadas; v_eu uuid := erp.eu(); v_master boolean := erp.sou_master();
        v_falta text; v_fase int; v_lista text; v_basta boolean := false;
begin
  select * into c from erp.compromissos where id = p_id for update;
  v_falta := erp._pedido_falta(c.id);
  if v_falta is not null then raise exception 'O pedido ainda não pode ser aprovado: %', v_falta; end if;
  -- o pedido que ficou completo nesta mesma transação ainda não tem a foto: fixa agora
  perform erp._pedido_fixar_alcadas(c.id);
  if exists (select 1 from erp.pedido_votos where compromisso_id = c.id and versao = c.aprovacao_versao and not aprovado) then
    raise exception 'O pedido foi recusado; mude o pedido para pedir a aprovação de novo';
  end if;
  if erp._pedido_versao_aprovada(c.id) then raise exception 'O pedido já está aprovado'; end if;
  if not p_aprovar and length(trim(coalesce(p_justificativa, ''))) = 0 then raise exception 'Recusar exige justificativa'; end if;
  if not v_master and v_eu in (c.criado_por, c.alterado_por) then raise exception 'Quem lançou ou alterou o pedido não aprova'; end if;

  if v_master then
    -- o master decide qualquer vaga; aprovando, vale por todas as que faltam, em todas as alçadas (Moises, 14/11/2026)
    if p_aprovar then
      insert into erp.pedido_votos (alcada_id, compromisso_id, versao, fase, lista, aprovado, justificativa, por)
      select a2.id, c.id, c.aprovacao_versao, i, a2.fases[i], true, p_justificativa, v_eu
        from erp.pedido_alcadas a2, generate_subscripts(a2.fases, 1) i
       where a2.compromisso_id = c.id and a2.versao = c.aprovacao_versao
         and not exists (select 1 from erp.pedido_votos v where v.alcada_id = a2.id and v.fase = i);
    else
      select a2.* into a from erp.pedido_alcadas a2
       where a2.compromisso_id = c.id and a2.versao = c.aprovacao_versao and erp._pedido_fase(a2) is not null
       order by a2.origem, a2.centro_custo_id, a2.divisao_id nulls first, a2.natureza_id nulls first limit 1;
      insert into erp.pedido_votos (alcada_id, compromisso_id, versao, fase, lista, aprovado, justificativa, por)
      values (a.id, c.id, c.aprovacao_versao, erp._pedido_fase(a), a.fases[erp._pedido_fase(a)], false, p_justificativa, v_eu);
    end if;
  else
    -- a primeira alçada pendente em que a pessoa tem a vez (em paralelo, qualquer vaga pendente que ocupa) e ainda não
    -- votou; a vaga que basta (a AD na linha sem centro) decide a alçada inteira
    select a2.* into a from erp.pedido_alcadas a2
     where a2.compromisso_id = c.id and a2.versao = c.aprovacao_versao and erp._pedido_fase(a2) is not null
       and not exists (select 1 from erp.pedido_votos v where v.alcada_id = a2.id and v.por = v_eu)
       and (exists (select 1 from generate_subscripts(a2.fases, 1) i
                     where (a2.paralelo or i = erp._pedido_fase(a2))
                       and erp._ocupa_vaga(a2.fases[i], a2.centro_custo_id, v_eu)
                       and not exists (select 1 from erp.pedido_votos v where v.alcada_id = a2.id and v.fase = i))
            or (a2.basta is not null and erp._ocupa_vaga(a2.basta, a2.centro_custo_id, v_eu)))
     order by a2.origem, a2.centro_custo_id, a2.divisao_id nulls first, a2.natureza_id nulls first limit 1;
    if a.id is null then raise exception 'Você não tem vaga a aprovar neste pedido agora'; end if;
    if a.basta is not null and erp._ocupa_vaga(a.basta, a.centro_custo_id, v_eu) then
      v_basta := true;
    end if;
    if v_basta and p_aprovar then
      insert into erp.pedido_votos (alcada_id, compromisso_id, versao, fase, lista, aprovado, justificativa, por)
      select a.id, c.id, c.aprovacao_versao, i, a.basta, true, p_justificativa, v_eu
        from generate_subscripts(a.fases, 1) i
       where not exists (select 1 from erp.pedido_votos v where v.alcada_id = a.id and v.fase = i);
    else
      -- em sequência, a vaga da vez; em paralelo, a primeira pendente que a pessoa ocupa (a da própria lista antes da
      -- que a AD ocupa no lugar da AF ou da AO)
      v_fase := erp._pedido_fase(a);
      if a.paralelo or v_basta then
        v_fase := (select i from generate_subscripts(a.fases, 1) i
                    where erp._ocupa_vaga(a.fases[i], a.centro_custo_id, v_eu)
                      and not exists (select 1 from erp.pedido_votos v where v.alcada_id = a.id and v.fase = i)
                    order by (a.fases[i] in ('AF','AO')
                              and not exists (select 1 from erp.listas_financeiro lf where lf.lista = a.fases[i] and lf.user_id = v_eu)), i
                    limit 1);
        if v_fase is null then v_fase := erp._pedido_fase(a); end if;   -- a AD recusando pela vaga que basta
      end if;
      v_lista := case when v_basta and not erp._ocupa_vaga(a.fases[v_fase], a.centro_custo_id, v_eu) then a.basta else a.fases[v_fase] end;
      insert into erp.pedido_votos (alcada_id, compromisso_id, versao, fase, lista, aprovado, justificativa, por)
      values (a.id, c.id, c.aprovacao_versao, v_fase, v_lista, p_aprovar, p_justificativa, v_eu);
    end if;
  end if;
  if not p_aprovar then return 'recusado'; end if;
  if not erp._pedido_versao_aprovada(c.id) then return 'pendente'; end if;
  insert into erp.pedido_aprovados (compromisso_id, versao) values (c.id, c.aprovacao_versao) on conflict do nothing;
  perform erp._pedido_sincronizar(c.id);
  return 'aprovado';
end $$;

select pg_temp.recriar('erp.decidir_compromisso(uuid,boolean,text)'::regprocedure, '981d2fe374a33f50ebd5ec66555aefb9',
$def$create or replace function erp.decidir_compromisso(p_compromisso uuid, p_aprovar boolean, p_justificativa text default null)
returns text language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
declare c erp.compromissos; v_eu uuid := erp.eu(); v_master boolean := erp.sou_master(); v record;
begin
  perform erp.exigir_editor();
  if v_eu is null then raise exception 'Usuário sem cadastro no ERP'; end if;
  select * into c from erp.compromissos where id = p_compromisso for update;
  if c.id is null or not erp.vejo_compromisso(c.id) then raise exception 'Contrato não existe'; end if;
  if not erp.compromisso_precisa_aprovacao(c.tipo) then raise exception 'Só contrato e assinatura recorrente passam por aprovação'; end if;
  if c.situacao <> 'ativo' then raise exception 'Só contrato ativo se aprova'; end if;
  -- o pedido de compra: as alçadas do pedido por divisão e natureza (Moises, 2/12/2026)
  if c.tipo = 'pedido' then return erp._decidir_pedido(c.id, p_aprovar, p_justificativa); end if;
  if exists (select 1 from erp.compromisso_aprovacoes where compromisso_id = c.id and versao = c.aprovacao_versao and not aprovado) then
    raise exception 'O contrato foi recusado; mude o contrato para pedir a aprovação de novo';
  end if;
  if erp.compromisso_aprovado(c.id) then raise exception 'O contrato já está aprovado'; end if;
  if not p_aprovar and length(trim(coalesce(p_justificativa, ''))) = 0 then raise exception 'Recusar exige justificativa'; end if;
  if not v_master and v_eu in (c.criado_por, c.alterado_por) then
    raise exception 'Quem lançou ou alterou o contrato não aprova';
  end if;
  if not v_master and exists (select 1 from erp.compromisso_aprovacoes
                               where compromisso_id = c.id and versao = c.aprovacao_versao and por = v_eu) then
    raise exception 'Você já aprovou este contrato';
  end if;
  if v_master then
    insert into erp.compromisso_aprovacoes (compromisso_id, versao, vaga, centro_custo_id, aprovado, justificativa, por)
    select c.id, c.aprovacao_versao, x.vaga, x.centro_custo_id, p_aprovar, p_justificativa, v_eu
      from erp.compromisso_vagas(c.id) x
     where not exists (select 1 from erp.compromisso_aprovacoes a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao
                         and a.vaga = x.vaga and a.centro_custo_id is not distinct from x.centro_custo_id)
     order by x.vaga, x.centro_custo_id
     limit case when p_aprovar then null else 1 end;
    return case when p_aprovar then 'aprovado' else 'recusado' end;
  end if;
  -- a primeira vaga pendente que a pessoa ocupa (o gestor do centro, ou a AF ou a AD no financeiro)
  select x.* into v from erp.compromisso_vagas(c.id) x
   where not exists (select 1 from erp.compromisso_aprovacoes a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao
                       and a.vaga = x.vaga and a.centro_custo_id is not distinct from x.centro_custo_id)
     and case when x.vaga = 'AREA' then erp._ocupa_vaga('AREA', x.centro_custo_id, v_eu)
              else erp._ocupa_vaga('AF', null, v_eu) end   -- 'AF' vale para a lista AF e para a AD
   order by x.vaga, x.centro_custo_id limit 1;
  if v.vaga is null then
    raise exception 'A aprovação deste contrato é do gestor de cada centro e da AF ou da AD';
  end if;
  insert into erp.compromisso_aprovacoes (compromisso_id, versao, vaga, centro_custo_id, aprovado, justificativa, por)
  values (c.id, c.aprovacao_versao, v.vaga, v.centro_custo_id, p_aprovar, p_justificativa, v_eu);
  return case when not p_aprovar then 'recusado' when erp.compromisso_aprovado(c.id) then 'aprovado' else 'pendente' end;
end $$$def$);

-- O pedido aprovado: a versão atual está em pedido_aprovados (o pedido ativo).
select pg_temp.recriar('erp.compromisso_aprovado(uuid)'::regprocedure, '4b2f5816a5400844a4daaa0f038fd895',
$def$create or replace function erp.compromisso_aprovado(p_id uuid) returns boolean language sql stable
security definer set search_path = erp, pg_catalog, pg_temp as $$
  select coalesce((
    select case when not erp.compromisso_precisa_aprovacao(c.tipo) then true
                when c.situacao <> 'ativo' then false
                when c.tipo = 'pedido' then exists (select 1 from erp.pedido_aprovados a
                                                     where a.compromisso_id = c.id and a.versao = c.aprovacao_versao)
                else not exists (select 1 from erp.compromisso_aprovacoes x
                                  where x.compromisso_id = c.id and x.versao = c.aprovacao_versao and not x.aprovado)
                     and not exists (select 1 from erp.compromisso_vagas(c.id) v
                                      where not exists (select 1 from erp.compromisso_aprovacoes x
                                                         where x.compromisso_id = c.id and x.versao = c.aprovacao_versao and x.aprovado
                                                           and x.vaga = v.vaga and x.centro_custo_id is not distinct from v.centro_custo_id)) end
      from erp.compromissos c where c.id = p_id), false) $$$def$);

-- O rito do contrato não vale mais para o pedido.
select pg_temp.recriar('erp.tg_pedido_aprova_completo()'::regprocedure, '6cabffebadb43e4f73341e7ad6642244',
$def$create or replace function erp.tg_pedido_aprova_completo() returns trigger language plpgsql as $$
begin
  if (select tipo from erp.compromissos where id = new.compromisso_id) = 'pedido' then
    raise exception 'O pedido se aprova pelas alçadas do pedido, não pelo rito do contrato';
  end if;
  return new;
end $$$def$);
drop trigger t_pedido_aprovado on erp.compromisso_aprovacoes;
drop function erp.tg_pedido_aprovado();

-- No fim da transação: além das somas e das previsões, fixa as alçadas da versão do pedido completo.
select pg_temp.recriar('erp.tg_pedido_fim()'::regprocedure, '722ef5328a58f066a9bacd61f9904430',
$def$create or replace function erp.tg_pedido_fim() returns trigger language plpgsql
security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_id uuid; c erp.compromissos; v_itens numeric; v_parc numeric;
begin
  if tg_table_name = 'compromissos' then v_id := new.id;
  elsif tg_op = 'DELETE' then v_id := old.compromisso_id;
  else v_id := new.compromisso_id;
  end if;
  select * into c from erp.compromissos where id = v_id;
  if c.id is null or c.tipo <> 'pedido' then return null; end if;
  select sum(valor) into v_itens from erp.pedido_itens where compromisso_id = c.id;
  select sum(valor) into v_parc from erp.pedido_parcelas where compromisso_id = c.id;
  if c.situacao = 'ativo' and v_itens is not null and v_itens <> c.valor_total then
    raise exception 'O pedido %: os itens somam R$ % e o pedido vale R$ %', c.numero,
      translate(to_char(v_itens, 'FM999,999,999,990.00'), ',.', '.,'), translate(to_char(c.valor_total, 'FM999,999,999,990.00'), ',.', '.,');
  end if;
  if c.situacao = 'ativo' and v_parc is not null and v_parc <> c.valor_total then
    raise exception 'O pedido %: as parcelas somam R$ % e o pedido vale R$ %', c.numero,
      translate(to_char(v_parc, 'FM999,999,999,990.00'), ',.', '.,'), translate(to_char(c.valor_total, 'FM999,999,999,990.00'), ',.', '.,');
  end if;
  perform erp._pedido_fixar_alcadas(c.id);
  perform erp._pedido_sincronizar(c.id);
  return null;
end $$$def$);

-- ---------------------------------------------------------------------------------------------
-- 5. Segurança: quem executa e de quem são as funções
-- ---------------------------------------------------------------------------------------------
select pg_temp.fechar('erp.tg_pedido_alcada_guarda()', false);
select pg_temp.fechar('erp._divisoes_acima(uuid)', false);
select pg_temp.fechar('erp._naturezas_acima(uuid)', false);
select pg_temp.fechar('erp._pedido_regra(uuid,uuid,uuid)', false);
select pg_temp.fechar('erp._pedido_janela(erp.compromissos,uuid,uuid)', false);
select pg_temp.fechar('erp._pedido_fixar_alcadas(uuid)', false);
select pg_temp.fechar('erp._pedido_fase(erp.pedido_alcadas)', false);
select pg_temp.fechar('erp._pedido_versao_aprovada(uuid)', false);
select pg_temp.fechar('erp._decidir_pedido(uuid,boolean,text)', false);
-- a decisão só pelo decidir_compromisso (do erp_situacao)
revoke execute on function erp._decidir_pedido(uuid, boolean, text) from erp_sistema, erp_conferencia, erp_reclassificacao, erp_acesso, erp_config;
-- as que gravam a foto, os votos e a aprovação concluída: definer do erp_situacao (chamadas pelo decidir_compromisso e
-- pelo gatilho do fim da transação, que já são do erp_situacao)
alter function erp._pedido_fixar_alcadas(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
alter function erp._decidir_pedido(uuid, boolean, text) security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp._pedido_fixar_alcadas(uuid)', 'erp_situacao');
select pg_temp.dono('erp._decidir_pedido(uuid,boolean,text)', 'erp_situacao');

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_situacao', 'erp', 'create') or has_schema_privilege('erp_conferencia', 'erp', 'create')
     or has_schema_privilege('erp_eventos', 'erp', 'create') then
    raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp._decidir_pedido(uuid,boolean,text)'::regprocedure) <> 'erp_situacao'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp._pedido_fixar_alcadas(uuid)'::regprocedure) <> 'erp_situacao'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.tg_evento_config()'::regprocedure) <> 'erp_eventos'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.decidir_compromisso(uuid,boolean,text)'::regprocedure) <> 'erp_situacao' then
    raise exception 'Conferência: dono das funções'; end if;
  if (select count(*) from pg_class where relnamespace = 'erp'::regnamespace
        and relname in ('alcadas_pedido', 'pedido_alcadas', 'pedido_votos') and relrowsecurity and relforcerowsecurity) <> 3 then
    raise exception 'Conferência: RLS das tabelas novas'; end if;
end $$;
revoke erp_conferencia, erp_situacao, erp_eventos from current_user;
commit;

-- Depois do commit (todas devem dar true)
select not has_function_privilege('authenticated', 'erp._decidir_pedido(uuid,boolean,text)', 'EXECUTE') as decidir_fora_da_api,
       not has_table_privilege('authenticated', 'erp.pedido_votos', 'INSERT') as votos_so_leitura,
       exists (select 1 from erp.regras_mudanca_config where tabela = 'alcadas_pedido') as no_pedido_de_mudanca,
       not exists (select 1 from pg_trigger where tgname = 't_pedido_aprovado') as rito_antigo_saiu;

-- Para desfazer (antes de configurar faixas do pedido): drop table erp.pedido_votos, erp.pedido_alcadas, erp.alcadas_pedido;
-- delete from erp.regras_mudanca_config where tabela = 'alcadas_pedido'; e recriar decidir_compromisso,
-- compromisso_aprovado, tg_pedido_aprova_completo, tg_pedido_fim, tg_pedido_aprovado (com o gatilho t_pedido_aprovado),
-- _chave_config, tg_so_admin e tg_evento_config com a versão anterior (migrations 20261202000100, 20261107000800 e
-- 20261117000400).
