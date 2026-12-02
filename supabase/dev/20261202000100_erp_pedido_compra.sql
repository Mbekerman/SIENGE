-- bkm_dev, 2/dez/2026: pedido de compra, parte 1 (migration 20261202000100). Colar inteiro no SQL Editor. Se algo
-- falhar, dá erro e nada fica. O corpo é o da migration (as funções recriadas conferem antes que a versão no banco é a
-- esperada). O script só se dá os papéis donos das funções (sem herdar, só set) durante a transação e os tira antes do
-- commit.
begin;
grant erp_conferencia, erp_situacao to current_user with inherit false, set true;

-- Pedido de compra, parte 1 (Moises, 2/12/2026: "Antes do piloto eu queria fazer o módulo de pedido de compras. Ele vai
-- rodar internamente, gerar o pedido de compras e as projeções de pagamento"; plano aprovado no mesmo dia, "Ok").
--
-- O pedido é o compromisso do tipo 'pedido' (o tipo já existia, sem uso) com:
--   - número próprio, sequencial no grupo, posto pelo banco (o fornecedor escreve "PEDIDO BKM n" na nota);
--   - itens (descrição, unidade, quantidade, preço unitário; o valor é quantidade × preço, em centavos);
--   - parcelas com a data prevista de pagamento e o valor;
--   - o rateio de sempre (núcleo, centro, divisão, subnível e natureza) e, se quiser, a forma de pagamento do cadastro
--     (erp.compromisso_pagamentos, a mesma das contas recorrentes).
-- Os itens e as parcelas, quando existem, somam o valor do pedido (conferido no fim da transação).
--
-- Aprovação nesta parte: a mesma do cadastro de contrato (o gestor de cada centro do rateio e a AF ou a AD; quem lançou
-- ou alterou não aprova; o master aprova tudo de uma vez). As regras por divisão e natureza, com aprovadores nominais e
-- a marca de título dispensado, entram na parte 2 e passam a valer no lugar deste rito.
-- Aprovar exige o pedido completo: rateio em 100%, itens e parcelas somando o valor.
--
-- Versão nova (volta à aprovação), decisão do Moises no plano: aumentar o valor, trocar o fornecedor, a empresa, a caução
-- ou o rateio (menos a natureza, que muda pela reclassificação). Diminuir o valor, mudar datas, parcelas, itens ou a
-- descrição não volta à aprovação.
--
-- O pedido aprovado vira previsões a pagar (origem 'pedido'): uma por parcela × linha do rateio, aprovadas pela versão do
-- pedido que as gerou. Entram no fluxo de caixa, no acumulado do mês da alçada (como toda previsão aberta) e na fila dos
-- títulos de previsão (PRV) do Sienge. Quando o pedido muda e continua aprovado, ou quando uma versão nova é aprovada, as
-- previsões são refeitas no fim da transação, mexendo só no que mudou: a previsão que continua igual fica (e o PRV dela
-- no Sienge também); a que mudou é cancelada (ou encerrada, se já foi consumida em parte) e vai para a lista de PRV a
-- apagar, e nasce outra. O que os títulos já consumiram não se mexe: sai das primeiras parcelas de cada linha.
-- Enquanto a versão nova espera aprovação, as previsões da versão aprovada continuam valendo (sem buraco no fluxo).
-- Pedido cancelado ou encerrado: as previsões abertas saem (canceladas, ou encerradas se já consumidas em parte).
-- A previsão do pedido não se cancela nem se encerra à mão: quem manda é o pedido.
--
-- Fica para as próximas partes: as regras de aprovação por divisão e natureza (2), o título do pedido com o ateste do
-- recebimento e a dispensa (3), as telas (4) e a nota casada pelo número do pedido (5).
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
-- 1. O pedido: número, itens e parcelas
-- ---------------------------------------------------------------------------------------------
create sequence erp.pedido_numero;
revoke all on sequence erp.pedido_numero from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke all on sequence erp.pedido_numero from anon; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then revoke all on sequence erp.pedido_numero from service_role; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then revoke all on sequence erp.pedido_numero from authenticated; end if;
end $$;
grant usage on sequence erp.pedido_numero to erp_situacao;

-- o número do pedido é único no grupo
create unique index compromissos_pedido_numero on erp.compromissos (numero) where tipo = 'pedido';

create table erp.pedido_itens (
  id             uuid primary key default gen_random_uuid(),
  compromisso_id uuid not null references erp.compromissos on delete cascade,
  ordem          int not null default 1 check (ordem > 0),
  descricao      text not null check (length(trim(descricao)) > 0 and char_length(descricao) <= 500),
  unidade        text check (unidade is null or (length(trim(unidade)) > 0 and char_length(unidade) <= 20)),
  quantidade     numeric(15,4) not null check (quantidade > 0),
  preco_unitario numeric(15,4) not null check (preco_unitario > 0),
  valor          numeric(15,2) generated always as (round(quantidade * preco_unitario, 2)) stored check (valor > 0)
);
create index on erp.pedido_itens (compromisso_id);

create table erp.pedido_parcelas (
  compromisso_id uuid not null references erp.compromissos on delete cascade,
  numero         int not null check (numero > 0),
  data_prevista  date not null,
  valor          numeric(15,2) not null check (valor > 0),
  primary key (compromisso_id, numero)
);

-- As versões aprovadas por inteiro: a previsão do pedido vale aprovada pela versão que a gerou.
create table erp.pedido_aprovados (
  compromisso_id uuid not null references erp.compromissos,
  versao         int not null,
  em             timestamptz not null default clock_timestamp(),
  primary key (compromisso_id, versao)
);

select pg_temp.tabela('pedido_itens');
select pg_temp.tabela('pedido_parcelas');
select pg_temp.tabela('pedido_aprovados');
-- itens e parcelas: lê quem vê o pedido e grava quem lança nele (como o mês a mês do contrato)
create policy perfil_le on erp.pedido_itens for select to authenticated using (erp.vejo_compromisso(compromisso_id));
create policy perfil_inclui on erp.pedido_itens for insert to authenticated with check (erp.lanco_compromisso(compromisso_id));
create policy perfil_altera on erp.pedido_itens for update to authenticated
  using (erp.lanco_compromisso(compromisso_id)) with check (erp.lanco_compromisso(compromisso_id));
create policy perfil_apaga on erp.pedido_itens for delete to authenticated using (erp.lanco_compromisso(compromisso_id));
create policy perfil_le on erp.pedido_parcelas for select to authenticated using (erp.vejo_compromisso(compromisso_id));
create policy perfil_inclui on erp.pedido_parcelas for insert to authenticated with check (erp.lanco_compromisso(compromisso_id));
create policy perfil_altera on erp.pedido_parcelas for update to authenticated
  using (erp.lanco_compromisso(compromisso_id)) with check (erp.lanco_compromisso(compromisso_id));
create policy perfil_apaga on erp.pedido_parcelas for delete to authenticated using (erp.lanco_compromisso(compromisso_id));
grant select, insert, update, delete on erp.pedido_itens, erp.pedido_parcelas to authenticated;
-- as aprovações concluídas: só lê quem vê o pedido; só o banco grava
create policy perfil_le on erp.pedido_aprovados for select to authenticated using (erp.vejo_compromisso(compromisso_id));
grant select on erp.pedido_aprovados to authenticated;
select pg_temp.auditar('pedido_itens', 'compromisso_id');
select pg_temp.auditar('pedido_parcelas', 'compromisso_id');
select pg_temp.auditar('pedido_aprovados', 'compromisso_id');

create function erp.tg_pedido_aprovado_guarda() returns trigger language plpgsql as $$
begin
  if tg_op <> 'INSERT' then raise exception 'A aprovação do pedido não se altera nem se apaga'; end if;
  if not erp.agindo_como('erp_situacao') then raise exception 'O pedido só se aprova por erp.decidir_compromisso'; end if;
  return new;
end $$;
create trigger t_guarda before insert or update or delete on erp.pedido_aprovados
  for each row execute function erp.tg_pedido_aprovado_guarda();

-- Itens e parcelas só no pedido ativo (o pedido apagado leva os dele).
create function erp.tg_pedido_linha() returns trigger language plpgsql as $$
declare v_tipo text; v_sit text;
begin
  if tg_op = 'UPDATE' and new.compromisso_id <> old.compromisso_id then
    raise exception 'A linha não muda de pedido';
  end if;
  select tipo, situacao into v_tipo, v_sit from erp.compromissos where id = coalesce(new.compromisso_id, old.compromisso_id);
  if v_tipo is null then return coalesce(new, old); end if;          -- o pedido está sendo apagado
  if v_tipo <> 'pedido' then raise exception 'Itens e parcelas são só do pedido de compra'; end if;
  if v_sit <> 'ativo' then raise exception 'O pedido não está ativo'; end if;
  return coalesce(new, old);
end $$;
create trigger t_pedido before insert or update or delete on erp.pedido_itens
  for each row execute function erp.tg_pedido_linha();
create trigger t_pedido before insert or update or delete on erp.pedido_parcelas
  for each row execute function erp.tg_pedido_linha();

-- O número: posto pelo banco no pedido novo (definer, para usar a sequência).
create function erp.tg_pedido_numero() returns trigger language plpgsql
security definer set search_path = erp, pg_catalog, pg_temp as $$
begin
  if new.tipo = 'pedido' then new.numero := nextval('erp.pedido_numero')::text; end if;
  return new;
end $$;
create trigger t_pedido_numero before insert on erp.compromissos
  for each row execute function erp.tg_pedido_numero();

-- O que não muda no pedido: o tipo, o número e a volta à situação ativa. O valor é obrigatório.
create function erp.tg_pedido_guarda() returns trigger language plpgsql as $$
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
  return new;
end $$;
create trigger t_pedido_guarda before insert or update on erp.compromissos
  for each row execute function erp.tg_pedido_guarda();

-- ---------------------------------------------------------------------------------------------
-- 2. Aprovação: o pedido passa pela aprovação do cadastro; versão nova só no que pesa
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.compromisso_precisa_aprovacao(text)'::regprocedure, '6883dd0638b997171db3407f57a8533f',
$def$create or replace function erp.compromisso_precisa_aprovacao(p_tipo text) returns boolean language sql immutable as
  $$ select p_tipo in ('contrato','assinatura','consumo','pedido') $$$def$);

select pg_temp.recriar('erp.tg_compromisso_versao()'::regprocedure, 'cefdf2c4674a1a9068f0e757d93b3253',
$def$create or replace function erp.tg_compromisso_versao() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.aprovacao_versao := 1;
    new.alterado_por := erp.autor();
    return new;
  end if;
  if new.aprovacao_versao <> old.aprovacao_versao and not erp.agindo_como('erp_situacao') then
    raise exception 'A versão da aprovação do contrato só muda pela alteração do contrato';
  end if;
  if new.alterado_por is distinct from old.alterado_por and not erp.agindo_como('erp_situacao') then
    raise exception 'Quem alterou o contrato é posto pelo sistema';
  end if;
  -- pedido de compra (Moises, 2/12/2026): volta à aprovação ao aumentar o valor ou trocar fornecedor, empresa ou
  -- caução; diminuir o valor e mudar datas não voltam
  if new.tipo = 'pedido' and old.tipo = 'pedido' then
    if (new.empresa_id, new.pessoa_id, new.caucao_percentual) is distinct from (old.empresa_id, old.pessoa_id, old.caucao_percentual)
       or new.valor_total > old.valor_total then
      new.aprovacao_versao := old.aprovacao_versao + 1;
      new.alterado_por := erp.autor();
    end if;
    return new;
  end if;
  -- o dia do vencimento da conta de consumo fica fora: muda com a fatura, sem nova aprovação
  if (new.empresa_id, new.tipo, new.pessoa_id, new.inicio, new.fim, new.valor_total, new.periodicidade, new.valor_periodo,
      case when new.tipo = 'consumo' then null else new.dia_vencimento end, new.caucao_percentual, new.instalacao, new.faixa_mensal, new.teto_anual)
     is distinct from
     (old.empresa_id, old.tipo, old.pessoa_id, old.inicio, old.fim, old.valor_total, old.periodicidade, old.valor_periodo,
      case when old.tipo = 'consumo' then null else old.dia_vencimento end, old.caucao_percentual, old.instalacao, old.faixa_mensal, old.teto_anual) then
    new.aprovacao_versao := old.aprovacao_versao + 1;
    new.alterado_por := erp.autor();
  end if;
  return new;
end $$$def$);

-- O pedido está pronto para aprovar? Nulo quando está; senão, o que falta.
create function erp._pedido_falta(p_id uuid) returns text language sql stable as $$
  select case
    when c.valor_total is null then 'Informe o valor do pedido'
    when not exists (select 1 from erp.pedido_itens i where i.compromisso_id = c.id) then 'O pedido não tem itens'
    when not exists (select 1 from erp.pedido_parcelas p where p.compromisso_id = c.id) then 'O pedido não tem parcelas'
    when (select sum(valor) from erp.pedido_itens i where i.compromisso_id = c.id) <> c.valor_total then
      format('Os itens somam R$ %s e o pedido vale R$ %s',
             translate(to_char((select sum(valor) from erp.pedido_itens i where i.compromisso_id = c.id), 'FM999,999,999,990.00'), ',.', '.,'),
             translate(to_char(c.valor_total, 'FM999,999,999,990.00'), ',.', '.,'))
    when (select sum(valor) from erp.pedido_parcelas p where p.compromisso_id = c.id) <> c.valor_total then
      format('As parcelas somam R$ %s e o pedido vale R$ %s',
             translate(to_char((select sum(valor) from erp.pedido_parcelas p where p.compromisso_id = c.id), 'FM999,999,999,990.00'), ',.', '.,'),
             translate(to_char(c.valor_total, 'FM999,999,999,990.00'), ',.', '.,'))
    when not erp.rateio_completo('compromisso', c.id) then 'O rateio do pedido não soma 100%'
  end
  from erp.compromissos c where c.id = p_id $$;

-- Aprovar exige o pedido completo (a recusa não).
create function erp.tg_pedido_aprova_completo() returns trigger language plpgsql as $$
declare v_falta text;
begin
  if not new.aprovado or (select tipo from erp.compromissos where id = new.compromisso_id) <> 'pedido' then return new; end if;
  v_falta := erp._pedido_falta(new.compromisso_id);
  if v_falta is not null then raise exception 'O pedido ainda não pode ser aprovado: %', v_falta; end if;
  return new;
end $$;
create trigger t_pedido_completo before insert on erp.compromisso_aprovacoes
  for each row execute function erp.tg_pedido_aprova_completo();

-- ---------------------------------------------------------------------------------------------
-- 3. As previsões do pedido
-- ---------------------------------------------------------------------------------------------
alter table erp.previsoes add column compromisso_versao int;
comment on column erp.previsoes.compromisso_versao is 'Previsão de pedido de compra: a versão do pedido que a gerou (e a aprova)';
alter table erp.previsoes drop constraint previsoes_origem_check,
  add constraint previsoes_origem_check
    check (origem in ('orcamento','assinatura','saldo_contrato','cronograma','manual','saldo_previsao','pedido')),
  add constraint previsoes_pedido_check
    check ((origem = 'pedido') = (compromisso_versao is not null) and (origem <> 'pedido' or compromisso_id is not null));
create index on erp.previsoes (compromisso_id, compromisso_versao) where origem = 'pedido';

select pg_temp.recriar('erp.tg_previsao_origem()'::regprocedure, '6c28ad469b35fe58d5d876218a0dbc9d',
$def$create or replace function erp.tg_previsao_origem() returns trigger language plpgsql as $$
begin
  if new.origem in ('assinatura','saldo_previsao','pedido') and not erp.agindo_como('erp_situacao') and not erp.sistema() then
    raise exception 'A previsão de origem % nasce da rotina (contrato ou saldo), não à mão', new.origem;
  end if;
  return new;
end $$$def$);

-- A previsão do pedido segue a aprovação do pedido (não tem alçada própria nem se decide sozinha).
select pg_temp.recriar('erp.previsao_do_contrato(uuid)'::regprocedure, '74546a83d31adc809f4f0c31e6d9ff82',
$def$create or replace function erp.previsao_do_contrato(p_id uuid) returns uuid language sql stable as $$
  select c.id from erp.previsoes p join erp.compromissos c on c.id = p.compromisso_id
   where p.id = p_id and p.origem in ('assinatura','pedido') and erp.compromisso_precisa_aprovacao(c.tipo) $$$def$);

select pg_temp.recriar('erp.previsao_aprovada(uuid)'::regprocedure, '4201f85b6cae69d5798f1bab9c6eb49c',
$def$create or replace function erp.previsao_aprovada(p_id uuid) returns boolean language sql stable
security definer set search_path = erp, pg_catalog, pg_temp as $$
  select coalesce((
    select case when p.sentido <> 'pagar' then true
                when p.situacao = 'cancelada' then false
                -- o saldo de uma previsão encerrada vale a aprovação da original (Moises, 17/11/2026)
                when p.origem_previsao_id is not null then erp.previsao_aprovada(p.origem_previsao_id)
                -- a do pedido de compra: aprovada pela versão do pedido que a gerou (Moises, 2/12/2026)
                when p.origem = 'pedido' then exists (select 1 from erp.compromissos c join erp.pedido_aprovados a on a.compromisso_id = c.id
                                                       where c.id = p.compromisso_id and c.situacao = 'ativo' and a.versao = p.compromisso_versao)
                when erp.previsao_do_contrato(p.id) is not null then erp.compromisso_aprovado(erp.previsao_do_contrato(p.id))
                else not exists (select 1 from erp.previsao_aprovacoes v where v.previsao_id = p.id and not v.aprovado)
                     and not exists (select 1 from erp.previsao_alcadas a where a.previsao_id = p.id and erp._fase_previsao(a) is not null) end
      from erp.previsoes p where p.id = p_id), false) $$$def$);

-- A previsão do pedido não se cancela nem se encerra à mão (nem pelo saldo × saving): quem manda é o pedido. Só o
-- banco (erp_situacao, que refaz as previsões do pedido) tira a previsão do pedido de aberta; o saldo × saving recusa.
create function erp.tg_previsao_do_pedido() returns trigger language plpgsql as $$
begin
  if old.origem = 'pedido' and not erp.agindo_como('erp_situacao')
     and (tg_op = 'DELETE' or (new.situacao in ('cancelada','encerrada') and old.situacao = 'aberta')) then
    raise exception 'A previsão do pedido segue o pedido: para tirá-la, diminua, mude ou encerre o pedido';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;
create trigger t_previsao_do_pedido before update of situacao or delete on erp.previsoes
  for each row execute function erp.tg_previsao_do_pedido();

-- S-151: a natureza do rateio de contrato, assinatura ou pedido muda só pela reclassificação (como a da
-- previsão, no tg_previsao_guarda). Sem isso o lançador trocava a natureza do pedido aprovado sem nova
-- aprovação (o tg_rateio_versao não sobe a versão quando só a natureza muda) e as previsões seguiam aprovadas.
create function erp.tg_compromisso_rateio_natureza() returns trigger language plpgsql as $$
begin
  if new.natureza_id is distinct from old.natureza_id and not erp.agindo_como('erp_reclassificacao') then
    raise exception 'A natureza do contrato ou do pedido muda só pela reclassificação';
  end if;
  return new;
end $$;
create trigger t_rateio_natureza before update of natureza_id on erp.compromisso_rateios
  for each row execute function erp.tg_compromisso_rateio_natureza();

select pg_temp.recriar('erp.encerrar_previsao(uuid, text, date)'::regprocedure, 'f33204814510ca4749f4c11ea5861c34',
$def$CREATE OR REPLACE FUNCTION erp.encerrar_previsao(p_previsao uuid, p_destino text, p_data date DEFAULT NULL::date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'erp', 'pg_catalog', 'pg_temp'
AS $function$
declare p erp.previsoes; v_saldo numeric; v_nova uuid;
begin
  perform erp.exigir_editor();
  select * into p from erp.previsoes where id = p_previsao for update;
  if p.id is null or not erp.vejo_previsao(p.id) then raise exception 'Previsão não existe'; end if;
  if not erp.lanco(p.nucleo_economico_id, p.centro_custo_id, p.natureza_id, p.criada_por, p.divisao_id) then
    raise exception 'Você não lança nesta previsão';
  end if;
  if p.situacao <> 'aberta' then raise exception 'Só previsão aberta se encerra'; end if;
  if p.orcamento_linha_id is not null then raise exception 'A previsão do orçamento de área se refaz sozinha'; end if;
  if p.origem = 'pedido' then raise exception 'A previsão do pedido segue o pedido: para tirá-la, diminua, mude ou encerre o pedido'; end if;
  if not exists (select 1 from erp.titulo_previsoes tp join erp.titulos t on t.id = tp.titulo_id
                  where tp.previsao_id = p.id and t.situacao <> 'cancelado') then
    raise exception 'A previsão ainda não foi consumida por nenhuma nota; para desistir, cancele';
  end if;
  v_saldo := erp._previsao_saldo(p.id);
  if p_destino = 'saving' then
    if p_data is not null then raise exception 'Saving não tem data'; end if;
  elsif p_destino = 'saldo' then
    if p_data is null then raise exception 'Informe a data em que o saldo será pago'; end if;
    if p_data < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'A data do saldo já passou'; end if;
    if not erp.previsao_aprovada(p.id) then raise exception 'A previsão original não está aprovada; lance o saldo como previsão nova'; end if;
  else
    raise exception 'Destino é saldo ou saving';
  end if;
  update erp.previsoes set situacao = 'encerrada' where id = p.id;
  if p_destino = 'saldo' then
    insert into erp.previsoes (empresa_id, sentido, origem, origem_previsao_id, compromisso_id, pessoa_id, nucleo_economico_id,
                               natureza_id, centro_custo_id, divisao_id, subdivisao_id, competencia, data_prevista, valor, descricao)
    values (p.empresa_id, p.sentido, 'saldo_previsao', p.id, p.compromisso_id, p.pessoa_id, p.nucleo_economico_id,
            p.natureza_id, p.centro_custo_id, p.divisao_id, p.subdivisao_id, erp.mes(p_data), p_data, v_saldo,
            left('Saldo · ' || coalesce(p.descricao, ''), 500))
    returning id into v_nova;
  end if;
  return v_nova;
end $function$$def$);

-- Refaz as previsões do pedido (definer erp_situacao, a única que grava a origem 'pedido').
create function erp._pedido_sincronizar(p_id uuid) returns void language plpgsql as $$
declare c erp.compromissos; r record; v_id uuid; v_usadas uuid[] := '{}';
begin
  select * into c from erp.compromissos where id = p_id for update;
  if c.id is null or c.tipo <> 'pedido' then return; end if;
  -- versão nova esperando aprovação: as previsões da versão aprovada continuam valendo
  if c.situacao = 'ativo'
     and not exists (select 1 from erp.pedido_aprovados a where a.compromisso_id = c.id and a.versao = c.aprovacao_versao) then
    return;
  end if;
  if c.situacao = 'ativo' then
    -- o que deve ficar aberto: cada parcela × linha do rateio, tirando o que os títulos já consumiram na linha (das
    -- primeiras parcelas para as últimas)
    for r in
      with alvo as (
        select p.numero, p.data_prevista, x.nucleo_economico_id, x.natureza_id, x.centro_custo_id, x.divisao_id, x.subdivisao_id, x.valor
          from erp.pedido_parcelas p cross join lateral erp.ratear('compromisso', c.id, p.valor) x
         where p.compromisso_id = c.id and x.valor > 0),
      consumo as (
        select q.nucleo_economico_id, q.natureza_id, q.centro_custo_id, q.divisao_id, q.subdivisao_id,
               sum(q.valor - erp._previsao_saldo(q.id)) as consumido
          from erp.previsoes q
         where q.compromisso_id = c.id and q.situacao <> 'cancelada'
         group by 1, 2, 3, 4, 5),
      acum as (
        select a.*, sum(a.valor) over (partition by a.nucleo_economico_id, a.natureza_id, a.centro_custo_id, a.divisao_id, a.subdivisao_id
                                         order by a.data_prevista, a.numero) as ate
          from alvo a)
      select a.numero, a.data_prevista, a.nucleo_economico_id, a.natureza_id, a.centro_custo_id, a.divisao_id, a.subdivisao_id,
             greatest(0, least(a.valor, a.ate - coalesce(k.consumido, 0))) as fica
        from acum a
        left join consumo k on k.nucleo_economico_id is not distinct from a.nucleo_economico_id and k.natureza_id = a.natureza_id
                           and k.centro_custo_id is not distinct from a.centro_custo_id and k.divisao_id is not distinct from a.divisao_id
                           and k.subdivisao_id is not distinct from a.subdivisao_id
       order by a.data_prevista, a.numero, a.centro_custo_id, a.natureza_id
    loop
      continue when r.fica <= 0;
      -- a previsão aberta igual (mesma data, mesma linha, mesmo saldo) fica como está
      select q.id into v_id from erp.previsoes q
       where q.compromisso_id = c.id and q.situacao = 'aberta' and q.origem = 'pedido' and not (q.id = any (v_usadas))
         and q.data_prevista = r.data_prevista and q.natureza_id = r.natureza_id
         and q.nucleo_economico_id is not distinct from r.nucleo_economico_id and q.centro_custo_id is not distinct from r.centro_custo_id
         and q.divisao_id is not distinct from r.divisao_id and q.subdivisao_id is not distinct from r.subdivisao_id
         and erp._previsao_saldo(q.id) = r.fica
       order by q.criada_em, q.id limit 1;
      if v_id is null then
        insert into erp.previsoes (empresa_id, origem, compromisso_id, compromisso_versao, pessoa_id, nucleo_economico_id, natureza_id,
                                   centro_custo_id, divisao_id, subdivisao_id, competencia, data_prevista, valor, descricao)
        values (c.empresa_id, 'pedido', c.id, c.aprovacao_versao, c.pessoa_id, r.nucleo_economico_id, r.natureza_id,
                r.centro_custo_id, r.divisao_id, r.subdivisao_id, erp.mes(r.data_prevista), r.data_prevista, r.fica,
                left('Pedido ' || c.numero || ' · parcela ' || r.numero || ' · ' || c.descricao, 500))
        returning id into v_id;
      end if;
      v_usadas := v_usadas || v_id;
    end loop;
  end if;
  -- o que sobrou aberto sai: cancelada, ou encerrada se já foi consumida em parte
  update erp.previsoes q set situacao = case when erp._previsao_saldo(q.id) < q.valor then 'encerrada' else 'cancelada' end
   where q.compromisso_id = c.id and q.situacao = 'aberta' and q.origem = 'pedido' and not (q.id = any (v_usadas));
end $$;

-- Aprovada a versão por inteiro: registra e gera as previsões.
create function erp.tg_pedido_aprovado() returns trigger language plpgsql as $$
declare c erp.compromissos;
begin
  select * into c from erp.compromissos where id = new.compromisso_id;
  if c.tipo <> 'pedido' or not new.aprovado or new.versao <> c.aprovacao_versao or not erp.compromisso_aprovado(c.id) then
    return null;
  end if;
  insert into erp.pedido_aprovados (compromisso_id, versao) values (c.id, c.aprovacao_versao) on conflict do nothing;
  perform erp._pedido_sincronizar(c.id);
  return null;
end $$;
create trigger t_pedido_aprovado after insert on erp.compromisso_aprovacoes
  for each row execute function erp.tg_pedido_aprovado();

-- No fim da transação: confere as somas do pedido e refaz as previsões (o pedido aprovado que mudou sem voltar à
-- aprovação, e o pedido que saiu de ativo).
create function erp.tg_pedido_fim() returns trigger language plpgsql as $$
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
  perform erp._pedido_sincronizar(c.id);
  return null;
end $$;
create constraint trigger t_pedido_fim after update on erp.compromissos deferrable initially deferred
  for each row execute function erp.tg_pedido_fim();
create constraint trigger t_pedido_fim after insert or update or delete on erp.compromisso_rateios deferrable initially deferred
  for each row execute function erp.tg_pedido_fim();
create constraint trigger t_pedido_fim after insert or update or delete on erp.pedido_itens deferrable initially deferred
  for each row execute function erp.tg_pedido_fim();
create constraint trigger t_pedido_fim after insert or update or delete on erp.pedido_parcelas deferrable initially deferred
  for each row execute function erp.tg_pedido_fim();

-- ---------------------------------------------------------------------------------------------
-- 4. Segurança: quem executa e de quem são as funções
-- ---------------------------------------------------------------------------------------------
-- só o banco: os gatilhos e as conferências que respondem sobre qualquer id
select pg_temp.fechar('erp.tg_pedido_aprovado_guarda()', false);
select pg_temp.fechar('erp.tg_pedido_linha()', false);
select pg_temp.fechar('erp.tg_pedido_numero()', false);
select pg_temp.fechar('erp.tg_pedido_guarda()', false);
select pg_temp.fechar('erp._pedido_falta(uuid)', false);
select pg_temp.fechar('erp.tg_pedido_aprova_completo()', false);
select pg_temp.fechar('erp.tg_previsao_do_pedido()', false);
select pg_temp.fechar('erp.tg_compromisso_rateio_natureza()', false);
select pg_temp.fechar('erp._pedido_sincronizar(uuid)', false);
select pg_temp.fechar('erp.tg_pedido_aprovado()', false);
select pg_temp.fechar('erp.tg_pedido_fim()', false);
-- as que gravam a previsão, a aprovação concluída e o número: definer do erp_situacao
alter function erp._pedido_sincronizar(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
alter function erp.tg_pedido_aprovado() security definer set search_path = erp, pg_catalog, pg_temp;
alter function erp.tg_pedido_fim() security definer set search_path = erp, pg_catalog, pg_temp;
alter function erp._pedido_falta(uuid) security definer set search_path = erp, pg_catalog, pg_temp;
select pg_temp.dono('erp._pedido_sincronizar(uuid)', 'erp_situacao');
select pg_temp.dono('erp.tg_pedido_aprovado()', 'erp_situacao');
select pg_temp.dono('erp.tg_pedido_fim()', 'erp_situacao');
select pg_temp.dono('erp.tg_pedido_numero()', 'erp_situacao');
select pg_temp.dono('erp._pedido_falta(uuid)', 'erp_conferencia');

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_situacao', 'erp', 'create') or has_schema_privilege('erp_conferencia', 'erp', 'create') then
    raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp._pedido_sincronizar(uuid)'::regprocedure) <> 'erp_situacao'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.previsao_aprovada(uuid)'::regprocedure) <> 'erp_conferencia'
     or not (select prosecdef from pg_proc where oid = 'erp.previsao_aprovada(uuid)'::regprocedure) then
    raise exception 'Conferência: dono das funções'; end if;
  if (select count(*) from pg_class where relnamespace = 'erp'::regnamespace
        and relname in ('pedido_itens', 'pedido_parcelas', 'pedido_aprovados') and relrowsecurity and relforcerowsecurity) <> 3 then
    raise exception 'Conferência: RLS das tabelas novas'; end if;
end $$;
revoke erp_conferencia, erp_situacao from current_user;
commit;

-- Depois do commit (todas devem dar true)
select erp.compromisso_precisa_aprovacao('pedido') as pedido_aprova,
       not has_function_privilege('authenticated', 'erp._pedido_sincronizar(uuid)', 'EXECUTE') as sinc_fora_da_api,
       not has_table_privilege('anon', 'erp.pedido_itens', 'SELECT') as anon_fora;

-- Para desfazer (antes de lançar pedido): drop trigger t_pedido_fim on erp.compromissos; drop trigger t_pedido_fim on
-- erp.compromisso_rateios; drop trigger t_pedido_aprovado on erp.compromisso_aprovacoes; drop trigger t_pedido_completo on
-- erp.compromisso_aprovacoes; drop trigger t_pedido_numero on erp.compromissos; drop trigger t_pedido_guarda on erp.compromissos;
-- drop trigger t_previsao_do_pedido on erp.previsoes; drop table erp.pedido_itens, erp.pedido_parcelas, erp.pedido_aprovados;
-- e recriar as 5 funções trocadas com a versão anterior (migrations 20261120000100, 20261120000300 e 20261117000300).
