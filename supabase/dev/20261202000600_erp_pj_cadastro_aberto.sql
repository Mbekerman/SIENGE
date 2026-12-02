-- bkm_dev, 2/dez/2026: cadastro do credor PJ aberto, trava das naturezas de remuneração e selo "Credor PJ" (migration
-- 20261202000600). Colar inteiro no SQL Editor. Se já foi aplicado, para logo no começo com o aviso e nada muda. Se algo
-- falhar, dá erro e nada fica. O corpo é o da migration; o script só se dá o papel dono das funções trocadas
-- (erp_conferencia, sem herdar, só set) durante a transação e o tira antes do commit.
begin;
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema = 'erp' and table_name = 'naturezas' and column_name = 'remuneracao') then
    raise exception 'Este SQL já foi aplicado no bkm_dev (erp.naturezas.remuneracao existe). Nada foi alterado.';
  end if;
end $$;
grant erp_conferencia to current_user with inherit false, set true;

-- O cadastro do credor PJ fica aberto e a remuneração dele continua escondida (Moises, 2/12/2026, no cartão do piloto do
-- Marketing: "Cadastro aberto, selo Credor PJ"; e "a natureza salário não deve nem aparecer, pra não ter esse lançamento
-- por engano").
--
-- Até aqui (migration 20261119000300) a pessoa marcada como PJ (pessoas.restrita) só aparecia para o master e os
-- designados, e só entrava em lançamento de PJ (natureza restrita). Assim ninguém lançava nela um reembolso, uma
-- passagem ou outra despesa comum, que tem de aparecer no centro de custo. Agora:
--   1. O cadastro (nome, documento, contato e papéis) de toda pessoa é lido por todo membro, a PJ inclusive. O que
--      continua escondido é o valor que se paga ao PJ como remuneração: a linha de natureza restrita (o PJ do plano),
--      que só o master e os designados veem, como sempre (migration 20261118000400).
--   2. Cadastrar, alterar ou apagar a pessoa PJ, pôr ou tirar papel dela continua só com o master e os designados; a
--      marca de PJ, só com o master (ou o sistema).
--   3. Qualquer um que lança usa a pessoa PJ como credor, emitente ou contratado (título, nota, contrato, pedido,
--      previsão, pagamento) com natureza comum, MENOS as naturezas de remuneração: a natureza (ou o galho acima dela) com
--      a marca nova naturezas.remuneracao (no plano da BKM, o grupo "Pessoal próprio": salários, férias e 13º, encargos,
--      ajuda de custo...). A remuneração do PJ vai na natureza restrita, que só o master e os designados lançam. A trava
--      vale também para quem vê o PJ, e o sistema passa (importação do Sienge).
--   4. Empresa do grupo, sócio e órgão da retenção continuam só com pessoa PJ por quem vê o PJ.
--   5. A marca de remuneração só o master (ou o sistema) põe ou tira.
--   6. O selo: api.fornecedores devolve `pj` ('pj', 'sem_classe' ou nulo) e api.naturezas_lancaveis devolve
--      `remuneracao`, para a tela esconder as naturezas de remuneração quando o credor é PJ; api.titulo devolve
--      'credor_pj' e api.credores_pj() lista os títulos com credor PJ, para o selo "Credor PJ" na lista e na gaveta.
-- A pessoa sem classificação (sem_classe, credor do Sienge que ninguém classificou) conta como PJ na trava (falha
-- fechada); o selo diz "sem classificação".
-- A auditoria continua como estava: a linha que fala de pessoa PJ, o administrador sem designação não lê.
-- Portabilidade: SQL puro.

-- Ferramenta da migration: troca trechos no corpo de uma função e a recria como o dono dela (a mesma da 20261125000100)
create function pg_temp.trocar(p_fn regprocedure, variadic p_pares text[]) returns void language plpgsql as $$
declare v text := pg_get_functiondef(p_fn); i int; v_n int; v_dono text; v_esq text; v_dar boolean;
begin
  for i in 1 .. coalesce(array_length(p_pares, 1), 0) by 2 loop
    v_n := (length(v) - length(replace(v, p_pares[i], ''))) / length(p_pares[i]);
    if v_n <> 1 then raise exception '%: trecho achado % vezes (esperado 1): %', p_fn, v_n, left(p_pares[i], 120); end if;
    v := replace(v, p_pares[i], p_pares[i + 1]);
  end loop;
  select pg_get_userbyid(p.proowner), n.nspname into v_dono, v_esq
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = p_fn;
  if v_dono = current_user then execute v; return; end if;
  v_dar := not has_schema_privilege(v_dono, v_esq, 'create');
  if v_dar then execute format('grant create on schema %I to %I', v_esq, v_dono); end if;
  execute format('set local role %I', v_dono);
  execute v;
  reset role;
  if v_dar then execute format('revoke create on schema %I from %I', v_esq, v_dono); end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 1. A marca de remuneração na natureza
-- ---------------------------------------------------------------------------------------------
alter table erp.naturezas add column remuneracao boolean not null default false;

-- a natureza é de remuneração? (ela ou um galho acima dela)
create function erp.natureza_remuneracao(p_natureza uuid) returns boolean language sql stable as $$
  with recursive g(id, mae_id, remuneracao) as (
    select id, mae_id, remuneracao from erp.naturezas where id = p_natureza
    union all select n.id, n.mae_id, n.remuneracao from erp.naturezas n join g on n.id = g.mae_id)
  select coalesce(bool_or(remuneracao), false) from g $$;

-- a marca só o master (ou o sistema) põe ou tira
create function erp.tg_natureza_remuneracao() returns trigger language plpgsql
  security definer set search_path = erp, pg_catalog, pg_temp as $$
begin
  if (tg_op = 'INSERT' and new.remuneracao or tg_op = 'UPDATE' and new.remuneracao is distinct from old.remuneracao)
     and not (erp.sistema() or erp.sou_master()) then
    raise exception 'A marca de remuneração da natureza só o master muda';
  end if;
  return new;
end $$;
create trigger t_natureza_remuneracao before insert or update of remuneracao on erp.naturezas
  for each row execute function erp.tg_natureza_remuneracao();

-- ---------------------------------------------------------------------------------------------
-- 2. A pessoa PJ no lançamento: qualquer um usa, sem natureza de remuneração
-- ---------------------------------------------------------------------------------------------
select pg_temp.trocar('erp.tg_pessoa_pj_uso()',
  $t$  if not erp.ve_pj(erp.eu()) then raise exception 'Pessoa PJ só o master e os designados usam'; end if;$t$,
  $t$  -- empresa do grupo, sócio e órgão da retenção: só quem vê o PJ
  if tg_table_name in ('empresas', 'participacoes', 'documento_retencoes') then
    if not erp.ve_pj(erp.eu()) then raise exception 'Pessoa PJ só o master e os designados usam'; end if;
    return new;
  end if;$t$,
  $t$    when 'previsoes' then v_comum := not erp.natureza_restrita((to_jsonb(new) ->> 'natureza_id')::uuid);
    when 'titulos' then v_comum := exists (select 1 from erp.titulo_rateios r where r.titulo_id = new.id and not erp.natureza_restrita(r.natureza_id));
    when 'documentos_fiscais' then v_comum := exists (select 1 from erp.documento_rateios r where r.documento_id = new.id and not erp.natureza_restrita(r.natureza_id));
    when 'compromissos' then v_comum := exists (select 1 from erp.compromisso_rateios r where r.compromisso_id = new.id and not erp.natureza_restrita(r.natureza_id));$t$,
  $t$    when 'previsoes' then v_comum := erp.natureza_remuneracao((to_jsonb(new) ->> 'natureza_id')::uuid)
                                      and not erp.natureza_restrita((to_jsonb(new) ->> 'natureza_id')::uuid);
    when 'titulos' then v_comum := exists (select 1 from erp.titulo_rateios r where r.titulo_id = new.id
                                             and erp.natureza_remuneracao(r.natureza_id) and not erp.natureza_restrita(r.natureza_id));
    when 'documentos_fiscais' then v_comum := exists (select 1 from erp.documento_rateios r where r.documento_id = new.id
                                             and erp.natureza_remuneracao(r.natureza_id) and not erp.natureza_restrita(r.natureza_id));
    when 'compromissos' then v_comum := exists (select 1 from erp.compromisso_rateios r where r.compromisso_id = new.id
                                             and erp.natureza_remuneracao(r.natureza_id) and not erp.natureza_restrita(r.natureza_id));$t$,
  $t$  if v_comum then raise exception 'Pessoa PJ só em lançamento de PJ: a natureza tem de ser restrita'; end if;$t$,
  $t$  if v_comum then raise exception 'Credor PJ não recebe por natureza de remuneração: a remuneração do PJ vai na natureza restrita'; end if;$t$);

-- a linha de natureza de remuneração (fora do PJ) não entra em título, nota, contrato ou pedido de pessoa PJ
select pg_temp.trocar('erp.tg_rateio_pessoa_pj()',
  $t$  if erp.sistema() or erp.natureza_restrita(new.natureza_id) then return null; end if;$t$,
  $t$  if erp.sistema() or erp.natureza_restrita(new.natureza_id) or not erp.natureza_remuneracao(new.natureza_id) then return null; end if;$t$,
  $t$    raise exception 'Pessoa PJ só em lançamento de PJ: a natureza tem de ser restrita';$t$,
  $t$    raise exception 'Credor PJ não recebe por natureza de remuneração: a remuneração do PJ vai na natureza restrita';$t$);

-- ---------------------------------------------------------------------------------------------
-- 3. Leitura do cadastro aberta; gravação da pessoa PJ e dos papéis dela, só com quem vê o PJ
-- ---------------------------------------------------------------------------------------------
drop policy perfil_le on erp.pessoas;
create policy perfil_le on erp.pessoas for select to authenticated using (erp.membro());

drop policy perfil_inclui on erp.pessoa_papeis;
drop policy perfil_altera on erp.pessoa_papeis;
drop policy perfil_apaga on erp.pessoa_papeis;
create policy perfil_inclui on erp.pessoa_papeis for insert to authenticated
  with check (erp.escrevo() and exists (select 1 from erp.pessoas p where p.id = pessoa_id and (not p.restrita or erp.vejo_pj())));
create policy perfil_altera on erp.pessoa_papeis for update to authenticated
  using (erp.escrevo() and exists (select 1 from erp.pessoas p where p.id = pessoa_id and (not p.restrita or erp.vejo_pj())))
  with check (erp.escrevo() and exists (select 1 from erp.pessoas p where p.id = pessoa_id and (not p.restrita or erp.vejo_pj())));
create policy perfil_apaga on erp.pessoa_papeis for delete to authenticated
  using (erp.escrevo() and exists (select 1 from erp.pessoas p where p.id = pessoa_id and (not p.restrita or erp.vejo_pj())));

-- ---------------------------------------------------------------------------------------------
-- 4. O selo e as listas da tela
-- ---------------------------------------------------------------------------------------------
-- o credor do título que a pessoa vê é PJ? 'pj', 'sem_classe' (credor que ninguém classificou, tratado como PJ) ou nulo
create function erp.credor_pj(p_titulo uuid) returns text language sql stable
set search_path = erp, pg_catalog, pg_temp as $$
  select case when p.sem_classe then 'sem_classe' else 'pj' end
    from erp.titulos t join erp.pessoas p on p.id = t.pessoa_id
   where t.id = p_titulo and p.restrita $$;

create function api.credores_pj() returns table (id uuid, pj text)
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select t.id, erp.credor_pj(t.id)
    from erp.titulos t
   where t.situacao not in ('quitado', 'cancelado') and erp.credor_pj(t.id) is not null $$;

do $$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('api.titulo(uuid)'::regprocedure);
  v_novo := replace(v_def, $r$'credor_novo', erp.credor_novo(t.id),$r$,
                           $r$'credor_novo', erp.credor_novo(t.id), 'credor_pj', erp.credor_pj(t.id),$r$);
  if v_novo = v_def then raise exception 'api.titulo: ponto de troca não achado'; end if;
  execute v_novo;
end $$;

drop function api.fornecedores(text);
create function api.fornecedores(p_busca text)
returns table (id uuid, nome text, nome_fantasia text, documento text, tipo text, pj text)
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select p.id, p.nome, p.nome_fantasia, p.documento, p.tipo,
         case when not p.restrita then null when p.sem_classe then 'sem_classe' else 'pj' end
    from erp.pessoas p
   where p.ativa and exists (select 1 from erp.pessoa_papeis pp where pp.pessoa_id = p.id and pp.papel = 'fornecedor')
     and (coalesce(trim(p_busca), '') = ''
          or p.nome ilike '%' || trim(p_busca) || '%' or p.nome_fantasia ilike '%' || trim(p_busca) || '%'
          -- pelo documento: com pelo menos 3 posições e um dígito (o CNPJ alfanumérico tem letras)
          or (length(regexp_replace(p_busca, '[^0-9A-Za-z]', '', 'g')) >= 3 and p_busca ~ '[0-9]'
              and p.documento like '%' || upper(regexp_replace(p_busca, '[^0-9A-Za-z]', '', 'g')) || '%'))
   order by p.nome
   limit 30 $$;

drop function api.naturezas_lancaveis(uuid, uuid, uuid);
create function api.naturezas_lancaveis(p_nucleo uuid, p_centro uuid, p_divisao uuid)
returns table (id uuid, codigo text, caminho text, restrita boolean, remuneracao boolean)
language sql stable security invoker set search_path = pg_catalog, pg_temp as $$
  select vn.id, vn.codigo, vn.caminho, n.restrita, erp.natureza_remuneracao(vn.id)
    from erp.v_naturezas vn join erp.naturezas n on n.id = vn.id
   where vn.ativa and not vn.so_orcado and erp.natureza_folha(vn.id)
     and erp.natureza_ligada(p_centro, p_divisao, vn.id)
     and erp.lanco(p_nucleo, p_centro, vn.id, erp.eu(),
                   (select coalesce(d.raiz_id, d.id) from erp.divisoes d where d.id = p_divisao))
   order by vn.caminho $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Permissões e dono
-- ---------------------------------------------------------------------------------------------
do $$
declare f regprocedure;
begin
  foreach f in array array['erp.natureza_remuneracao(uuid)'::regprocedure, 'erp.tg_natureza_remuneracao()'::regprocedure,
                           'erp.credor_pj(uuid)'::regprocedure, 'api.credores_pj()'::regprocedure,
                           'api.fornecedores(text)'::regprocedure, 'api.naturezas_lancaveis(uuid, uuid, uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  end loop;
  -- a tela chama as quatro de leitura; o gatilho não é chamado por ninguém
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function erp.natureza_remuneracao(uuid), erp.credor_pj(uuid), api.credores_pj(), api.fornecedores(text),
      api.naturezas_lancaveis(uuid, uuid, uuid) to authenticated;
    revoke execute on function erp.tg_natureza_remuneracao() from authenticated;
  end if;
end $$;
grant execute on function erp.natureza_remuneracao(uuid), erp.credor_pj(uuid), erp.tg_natureza_remuneracao()
  to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;
-- o gatilho é do erp_conferencia, como os outros do PJ (o novo dono precisa de CREATE no esquema só durante a troca)
create temp table _pj_aberto_create as
  select r from unnest(array['erp_conferencia']) r where not has_schema_privilege(r, 'erp', 'create');
do $$ declare v text; begin
  for v in select r from _pj_aberto_create loop execute format('grant create on schema erp to %I', v); end loop;
end $$;
alter function erp.tg_natureza_remuneracao() owner to erp_conferencia;
do $$ declare v text; begin
  for v in select r from _pj_aberto_create loop execute format('revoke create on schema erp from %I', v); end loop;
end $$;
drop table _pj_aberto_create;

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_conferencia', 'erp', 'create') then raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.tg_natureza_remuneracao()'::regprocedure) <> 'erp_conferencia'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.tg_pessoa_pj_uso()'::regprocedure) <> 'erp_conferencia'
     or (select pg_get_userbyid(proowner) from pg_proc where oid = 'erp.tg_rateio_pessoa_pj()'::regprocedure) <> 'erp_conferencia' then
    raise exception 'Conferência: dono das funções do PJ';
  end if;
  if has_function_privilege('anon', 'api.fornecedores(text)', 'execute')
     or not has_function_privilege('authenticated', 'api.credores_pj()', 'execute')
     or has_function_privilege('authenticated', 'erp.tg_natureza_remuneracao()', 'execute') then
    raise exception 'Conferência: permissões';
  end if;
  if pg_get_functiondef('api.titulo(uuid)'::regprocedure) not like '%credor_pj%' then raise exception 'Conferência: api.titulo'; end if;
end $$;
revoke erp_conferencia from current_user;
commit;

-- Para desfazer: o gatilho volta pela migration 20261119000300 (as funções erp.tg_pessoa_pj_uso e erp.tg_rateio_pessoa_pj
-- e as políticas de erp.pessoas e erp.pessoa_papeis), e sai a coluna erp.naturezas.remuneracao com o gatilho dela.
