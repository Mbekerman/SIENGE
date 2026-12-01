-- bkm_dev, 1/dez/2026: certificado A1 das empresas pela tela Empresas (migration 20261201000100). Colar inteiro no SQL
-- Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration. O script só se dá os papéis donos das funções
-- (sem herdar, só set) durante a transação e os tira antes do commit.
-- Nada de certificado nem senha passa por aqui: o banco guarda só quem mandou, quando, o titular, a validade e a
-- impressão digital.
begin;
grant erp_conferencia, erp_situacao to current_user with inherit false, set true;
-- erp_sistema: no bkm_dev o postgres já o tem (set true, inherit false, dado em 17/11). Só dá (e tira no fim) se ainda
-- não tiver; nunca mexe no grant que já existe.
do $$ begin
  if not exists (select 1 from pg_auth_members where roleid = 'erp_sistema'::regrole and member = current_user::regrole and set_option) then
    execute format('grant erp_sistema to %I with inherit false, set true', current_user);
    perform set_config('bkm.tirar_erp_sistema', 'sim', true);
  end if;
end $$;

-- Certificado A1 das empresas pela tela (Moises, 1/12/2026: "a gente precisa criar um painel no ERP pra incluir novas
-- SPE's por lá, subindo o certificado e a senha"; cartão do mesmo dia: sobem e trocam o master, AF e AD).
--
-- O certificado e a senha NUNCA passam pelo banco. O navegador manda o .pfx e a senha ao serviço erp-certificados
-- (servicos/certificados, Cloud Run), que:
--   1. pergunta ao banco, com o login da pessoa, se ela pode (api.certificado_autorizar) e qual o CNPJ da empresa;
--   2. abre o .pfx na memória, confere que a chave é do certificado, que o certificado é da empresa e está no prazo;
--   3. grava chave + certificado (PEM) no Secret Manager, num segredo notas-cert-*, onde só sabe gravar (não lê);
--   4. registra aqui, com o login da pessoa, quem mandou, quando, o titular, a validade e a impressão digital
--      (api.registrar_certificado). O master é avisado (evento crítico).
-- O serviço da busca de notas lê os certificados do Secret Manager a cada rodada e grava aqui o que viu
-- (erp.registrar_certificado_visto): a validade que a tela mostra é a do certificado que está em uso de verdade, não a
-- que a pessoa registrou.
-- Portabilidade: SQL puro.

-- ---------------------------------------------------------------------------------------------
-- Ferramentas (as mesmas das migrations anteriores)
-- ---------------------------------------------------------------------------------------------
create function pg_temp.dono(p_fn regprocedure, p_dono text) returns void language plpgsql as $$
declare v_dar boolean := not has_schema_privilege(p_dono, 'erp', 'create');
begin
  if v_dar then execute format('grant create on schema erp to %I', p_dono); end if;
  execute format('alter function %s owner to %I', p_fn, p_dono);
  if v_dar then execute format('revoke create on schema erp from %I', p_dono); end if;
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

-- ---------------------------------------------------------------------------------------------
-- 1. Uma linha por empresa: o último envio e o que a busca viu
-- ---------------------------------------------------------------------------------------------
create table erp.certificados_empresa (
  empresa_id       uuid primary key references erp.empresas,
  -- o último envio pela tela (o histórico fica na auditoria)
  enviado_por      uuid references erp.usuarios,
  enviado_em       timestamptz,
  titular          text check (titular is null or char_length(titular) <= 300),
  valido_ate       timestamptz,
  impressao        text check (impressao is null or impressao ~ '^[0-9a-f]{64}$'),   -- SHA-256 do certificado
  -- o que o serviço da busca viu no Secret Manager na última rodada
  visto_em         timestamptz,
  visto_valido_ate timestamptz,
  visto_impressao  text check (visto_impressao is null or visto_impressao ~ '^[0-9a-f]{64}$')
);

do $$ begin
  revoke all on erp.certificados_empresa from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke all on erp.certificados_empresa from anon; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then revoke all on erp.certificados_empresa from service_role; end if;
  revoke all on erp.certificados_empresa from authenticated;
end $$;
alter table erp.certificados_empresa enable row level security;
alter table erp.certificados_empresa force row level security;
create policy sistema on erp.certificados_empresa using (erp.sistema()) with check (erp.sistema());
create policy conferencia on erp.certificados_empresa for select to erp_conferencia using (true);
create policy operacao on erp.certificados_empresa to erp_situacao, erp_reclassificacao, erp_acesso using (true) with check (true);
create trigger t_nao_trunca before truncate on erp.certificados_empresa for each statement execute function erp.tg_recusa_truncate();
grant select, insert, update, delete on erp.certificados_empresa to erp_sistema, erp_situacao, erp_reclassificacao, erp_acesso;
grant select on erp.certificados_empresa to erp_conferencia;
-- a validade e quem mandou não são segredo: todo membro lê (a tela Empresas)
create policy perfil_le on erp.certificados_empresa for select to authenticated using (erp.membro());
grant select on erp.certificados_empresa to authenticated;
select pg_temp.auditar('certificados_empresa', 'empresa_id');

-- ---------------------------------------------------------------------------------------------
-- 2. Quem sobe: o master, AF e AD
-- ---------------------------------------------------------------------------------------------
create function erp.subo_certificado() returns boolean language sql stable as $$
  select erp.membro() and (erp.sou_master() or erp.estou_nas_listas(array['AF', 'AD'])) $$;

-- O serviço pergunta, com o login da pessoa, antes de abrir o arquivo: devolve o CNPJ (só dígitos) da empresa ativa.
create function erp.certificado_autorizar(p_empresa uuid) returns text language plpgsql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_doc text;
begin
  if not erp.subo_certificado() then
    raise exception 'Só o master, AF e AD sobem o certificado A1 da empresa';
  end if;
  select regexp_replace(p.documento, '\D', '', 'g') into v_doc
    from erp.empresas e join erp.pessoas p on p.id = e.pessoa_id where e.id = p_empresa and e.ativa;
  if v_doc is null then raise exception 'Empresa não encontrada ou inativa'; end if;
  if v_doc !~ '^\d{14}$' then raise exception 'A empresa não tem CNPJ no cadastro'; end if;
  return v_doc;
end $$;

-- O serviço registra o envio, com o login da pessoa, depois de gravar no Secret Manager.
create function erp.registrar_certificado(p_empresa uuid, p_cnpj text, p_titular text, p_valido_ate timestamptz, p_impressao text)
returns void language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
begin
  if erp.certificado_autorizar(p_empresa) is distinct from p_cnpj then
    raise exception 'O certificado não é desta empresa';
  end if;
  if p_valido_ate is null or p_valido_ate <= now() then raise exception 'Certificado vencido'; end if;
  if p_impressao is null or p_impressao !~ '^[0-9a-f]{64}$' then raise exception 'Impressão digital inválida'; end if;
  insert into erp.certificados_empresa (empresa_id, enviado_por, enviado_em, titular, valido_ate, impressao)
  values (p_empresa, erp.eu(), now(), left(p_titular, 300), p_valido_ate, p_impressao)
  on conflict (empresa_id) do update set enviado_por = excluded.enviado_por, enviado_em = excluded.enviado_em,
    titular = excluded.titular, valido_ate = excluded.valido_ate, impressao = excluded.impressao;
  perform erp.registrar_evento('certificado_a1', 'certificados_empresa', p_empresa::text, null, null,
    jsonb_build_object('empresa_id', p_empresa, 'titular', left(p_titular, 300), 'valido_ate', p_valido_ate));
end $$;

-- O serviço da busca registra o certificado que achou no Secret Manager (só ele: erp.sistema()).
create function erp.registrar_certificado_visto(p_empresa uuid, p_valido_ate timestamptz, p_impressao text)
returns void language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
begin
  if not erp.sistema() then raise exception 'Só o serviço da busca'; end if;
  if p_impressao is null or p_impressao !~ '^[0-9a-f]{64}$' then raise exception 'Impressão digital inválida'; end if;
  insert into erp.certificados_empresa (empresa_id, visto_em, visto_valido_ate, visto_impressao)
  values (p_empresa, now(), p_valido_ate, p_impressao)
  on conflict (empresa_id) do update set visto_em = excluded.visto_em, visto_valido_ate = excluded.visto_valido_ate,
    visto_impressao = excluded.visto_impressao;
end $$;

do $$
declare f regprocedure;
begin
  foreach f in array array['erp.subo_certificado()', 'erp.certificado_autorizar(uuid)',
    'erp.registrar_certificado(uuid, text, text, timestamptz, text)', 'erp.registrar_certificado_visto(uuid, timestamptz, text)']::regprocedure[] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  end loop;
  -- quem está logado: a conferência e as duas do serviço de certificados
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function erp.subo_certificado(), erp.certificado_autorizar(uuid),
      erp.registrar_certificado(uuid, text, text, timestamptz, text) to authenticated;
  end if;
  grant execute on function erp.subo_certificado() to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;
  -- a que registra (dona erp_situacao) confere pela que autoriza
  grant execute on function erp.certificado_autorizar(uuid) to erp_situacao;
  -- o login da busca: só a que registra o que viu
  grant execute on function erp.registrar_certificado_visto(uuid, timestamptz, text) to erp_busca_notas;
end $$;
select pg_temp.dono('erp.certificado_autorizar(uuid)', 'erp_conferencia');
select pg_temp.dono('erp.registrar_certificado(uuid, text, text, timestamptz, text)', 'erp_situacao');
select pg_temp.dono('erp.registrar_certificado_visto(uuid, timestamptz, text)', 'erp_situacao');

-- o aviso ao master (crítico: um A1 assina em nome da empresa)
do $$ begin
  set local role erp_sistema;
  insert into erp.tipos_evento (codigo, rotulo, modulo, critico) values
    ('certificado_a1', 'Certificado A1 de empresa enviado ou trocado', 'configuracao', true);
  reset role;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. A tela
-- ---------------------------------------------------------------------------------------------
-- Os certificados das empresas que a pessoa vê, e se ela pode subir.
create function api.certificados() returns jsonb language sql stable security invoker
set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'posso_subir', erp.subo_certificado(),
    'empresas', coalesce((select jsonb_agg(jsonb_build_object(
        'empresa_id', c.empresa_id,
        'enviado_em', c.enviado_em,
        'enviado_por', (select u.nome from erp.usuarios u where u.id = c.enviado_por),
        'titular', c.titular,
        'valido_ate', c.valido_ate,
        'impressao', c.impressao,
        'visto_em', c.visto_em,
        'visto_valido_ate', c.visto_valido_ate,
        'em_uso', c.visto_impressao is not null and c.visto_impressao = c.impressao))
      from erp.certificados_empresa c), '[]'::jsonb)) $$;

create function api.certificado_autorizar(p_empresa uuid) returns text language sql volatile security invoker
set search_path = pg_catalog, pg_temp as $$ select erp.certificado_autorizar(p_empresa) $$;

create function api.registrar_certificado(p_empresa uuid, p_cnpj text, p_titular text, p_valido_ate timestamptz, p_impressao text)
returns void language sql volatile security invoker set search_path = pg_catalog, pg_temp as $$
  select erp.registrar_certificado(p_empresa, p_cnpj, p_titular, p_valido_ate, p_impressao) $$;

do $$
declare f text;
begin
  foreach f in array array['api.certificados()', 'api.certificado_autorizar(uuid)',
                           'api.registrar_certificado(uuid, text, text, timestamptz, text)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    if exists (select 1 from pg_roles where rolname = 'authenticated') then execute format('grant execute on function %s to authenticated', f); end if;
  end loop;
end $$;

-- conferência antes do commit
do $$ begin
  if exists (select 1 from pg_namespace n where n.nspname = 'erp'
              and (has_schema_privilege('erp_conferencia', n.oid, 'create') or has_schema_privilege('erp_situacao', n.oid, 'create'))) then
    raise exception 'Conferência: create no esquema sobrou';
  end if;
  if not exists (select 1 from erp.tipos_evento where codigo = 'certificado_a1' and critico) then raise exception 'Conferência: tipo de evento'; end if;
end $$;
revoke erp_conferencia, erp_situacao from current_user;
do $$ begin
  if current_setting('bkm.tirar_erp_sistema', true) = 'sim' then execute format('revoke erp_sistema from %I', current_user); end if;
end $$;
commit;

-- Depois do commit (todas devem dar true)
select (select relforcerowsecurity from pg_class where oid = 'erp.certificados_empresa'::regclass) as rls_forcado,
       has_function_privilege('authenticated', 'api.certificados()', 'EXECUTE') as tela_na_api,
       not has_function_privilege('anon', 'api.certificados()', 'EXECUTE') as anon_fora,
       not has_function_privilege('authenticated', 'erp.registrar_certificado_visto(uuid, timestamptz, text)', 'EXECUTE') as visto_fechado,
       has_function_privilege('erp_busca_notas', 'erp.registrar_certificado_visto(uuid, timestamptz, text)', 'EXECUTE') as busca_registra,
       (select pg_get_userbyid(proowner) = 'erp_conferencia' from pg_proc where oid = 'erp.certificado_autorizar(uuid)'::regprocedure) as dono_autorizar,
       (select pg_get_userbyid(proowner) = 'erp_situacao' from pg_proc where oid = 'erp.registrar_certificado(uuid, text, text, timestamptz, text)'::regprocedure) as dono_registrar;

-- Para desfazer (antes de algum envio): drop function api.registrar_certificado(uuid, text, text, timestamptz, text),
-- api.certificado_autorizar(uuid), api.certificados(), erp.registrar_certificado_visto(uuid, timestamptz, text),
-- erp.registrar_certificado(uuid, text, text, timestamptz, text), erp.certificado_autorizar(uuid), erp.subo_certificado();
-- drop table erp.certificados_empresa; delete from erp.tipos_evento where codigo = 'certificado_a1';
