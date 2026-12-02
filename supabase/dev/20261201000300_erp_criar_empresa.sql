-- bkm_dev, 1/dez/2026: Nova empresa pela tela Empresas (migration 20261201000300). Colar inteiro no SQL Editor. Se algo
-- falhar, dá erro e nada fica. O corpo é o da migration. O script só se dá os papéis donos das funções (sem herdar, só
-- set) durante a transação e os tira antes do commit.
begin;
grant erp_situacao to current_user with inherit false, set true;
-- erp_sistema: no bkm_dev o postgres já o tem (set true, inherit false, dado em 17/11). Só dá (e tira no fim) se ainda
-- não tiver; nunca mexe no grant que já existe.
do $$ begin
  if not exists (select 1 from pg_auth_members where roleid = 'erp_sistema'::regrole and member = current_user::regrole and set_option) then
    execute format('grant erp_sistema to %I with inherit false, set true', current_user);
    perform set_config('bkm.tirar_erp_sistema', 'sim', true);
  end if;
end $$;

-- Nova empresa pela tela (Moises, 1/12/2026: "Quero" a tela para criar empresa nova, depois do painel do certificado A1;
-- quem cria: master, AF e AD, na hora, com aviso ao master, a opção recomendada no cartão do mesmo dia).
--
-- O que nasce: a pessoa jurídica (CNPJ, razão social, nome fantasia) e a empresa do grupo (tipo e apelido). Se o CNPJ
-- já está no cadastro de pessoas (um fornecedor vindo do Sienge, por exemplo), a pessoa é a mesma: a razão social e o
-- nome fantasia passam a ser os digitados, e a empresa se liga a ela. CNPJ já de outra empresa do grupo é recusado.
-- Fica de fora por ora: sócios, empreendimento, núcleo econômico e a ligação com a empresa no Sienge (seguem pelo
-- banco até terem tela).
-- Portabilidade: SQL puro.

create function pg_temp.dono(p_fn regprocedure, p_dono text) returns void language plpgsql as $$
declare v_dar boolean := not has_schema_privilege(p_dono, 'erp', 'create');
begin
  if v_dar then execute format('grant create on schema erp to %I', p_dono); end if;
  execute format('alter function %s owner to %I', p_fn, p_dono);
  if v_dar then execute format('revoke create on schema erp from %I', p_dono); end if;
end $$;

-- Quem cria empresa: o master, AF e AD.
create function erp.crio_empresa() returns boolean language sql stable as $$
  select erp.membro() and (erp.sou_master() or erp.estou_nas_listas(array['AF', 'AD'])) $$;

create function erp.criar_empresa(p_cnpj text, p_razao_social text, p_nome_fantasia text, p_tipo text, p_apelido text)
returns uuid language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
declare
  v_cnpj text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
  v_razao text := nullif(btrim(regexp_replace(coalesce(p_razao_social, ''), '\s+', ' ', 'g')), '');
  v_fantasia text := nullif(btrim(regexp_replace(coalesce(p_nome_fantasia, ''), '\s+', ' ', 'g')), '');
  v_pessoa uuid; v_tipo_pessoa text; v_restrita boolean; v_empresa uuid;
begin
  if not erp.crio_empresa() then raise exception 'Só o master, AF e AD criam empresa'; end if;
  if exists (select 1 from erp.empresas e join erp.pessoas p on p.id = e.pessoa_id where p.documento = v_cnpj) then
    raise exception 'Já existe uma empresa do grupo com este CNPJ';
  end if;
  if not erp.cnpj_valido(v_cnpj) then raise exception 'CNPJ inválido'; end if;
  if v_razao is null or char_length(v_razao) not between 3 and 200 then raise exception 'A razão social tem de 3 a 200 letras'; end if;
  if v_fantasia is not null and char_length(v_fantasia) > 200 then raise exception 'O nome fantasia tem até 200 letras'; end if;
  if p_tipo is null or p_tipo not in ('holding', 'incorporadora', 'construtora', 'spe', 'outra') then raise exception 'Tipo inválido'; end if;

  select id, tipo, restrita into v_pessoa, v_tipo_pessoa, v_restrita from erp.pessoas where documento = v_cnpj;
  if v_pessoa is not null then
    -- pessoa restrita (PJ) não vira empresa do grupo. A recusa em si mostra que o CNPJ é restrito a quem não vê PJ
    -- (S-150): por isso não desfaz nada com raise; registra a tentativa, que avisa o master na hora com quem tentou
    -- (Moises, 1/12/2026), e devolve nulo, que a tela mostra como recusa.
    if v_restrita or v_tipo_pessoa <> 'juridica' then
      perform erp.registrar_evento('empresa_recusada_restrita', 'pessoas', v_pessoa::text, null, null,
        jsonb_build_object('cnpj', v_cnpj, 'razao_social_digitada', v_razao, 'tipo', p_tipo));
      return null;
    end if;
    update erp.pessoas set nome = v_razao, nome_fantasia = coalesce(v_fantasia, nome_fantasia), ativa = true where id = v_pessoa;
  else
    insert into erp.pessoas (tipo, nome, nome_fantasia, documento) values ('juridica', v_razao, v_fantasia, v_cnpj)
    returning id into v_pessoa;
  end if;

  -- o apelido passa pelas regras de sempre (gatilho t_apelido: tamanho, repetido, nome de outra empresa)
  insert into erp.empresas (pessoa_id, tipo, apelido) values (v_pessoa, p_tipo, p_apelido) returning id into v_empresa;
  perform erp.registrar_evento('empresa_criada', 'empresas', v_empresa::text, null, null,
    jsonb_build_object('empresa_id', v_empresa, 'razao_social', v_razao, 'tipo', p_tipo));
  return v_empresa;
end $$;

do $$
declare f regprocedure;
begin
  foreach f in array array['erp.crio_empresa()', 'erp.criar_empresa(text, text, text, text, text)']::regprocedure[] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  end loop;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function erp.crio_empresa(), erp.criar_empresa(text, text, text, text, text) to authenticated;
  end if;
  grant execute on function erp.crio_empresa() to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;
end $$;
select pg_temp.dono('erp.criar_empresa(text, text, text, text, text)', 'erp_situacao');

-- o aviso ao master (crítico: empresa nova recebe certificado, títulos e pagamentos)
do $$ begin
  set local role erp_sistema;
  insert into erp.tipos_evento (codigo, rotulo, modulo, critico) values
    ('empresa_criada', 'Empresa do grupo criada', 'configuracao', true),
    ('empresa_recusada_restrita', 'Tentativa de criar empresa com CNPJ restrito', 'configuracao', true);
  reset role;
end $$;

-- A tela
create function api.posso_criar_empresa() returns boolean language sql stable security invoker
set search_path = pg_catalog, pg_temp as $$ select erp.crio_empresa() $$;

create function api.criar_empresa(p_cnpj text, p_razao_social text, p_nome_fantasia text, p_tipo text, p_apelido text)
returns uuid language sql volatile security invoker set search_path = pg_catalog, pg_temp as $$
  select erp.criar_empresa(p_cnpj, p_razao_social, p_nome_fantasia, p_tipo, p_apelido) $$;

do $$
declare f text;
begin
  foreach f in array array['api.posso_criar_empresa()', 'api.criar_empresa(text, text, text, text, text)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    if exists (select 1 from pg_roles where rolname = 'authenticated') then execute format('grant execute on function %s to authenticated', f); end if;
  end loop;
end $$;

-- conferência antes do commit
do $$ begin
  if has_schema_privilege('erp_situacao', 'erp', 'create') then raise exception 'Conferência: create no esquema sobrou'; end if;
  if (select count(*) from erp.tipos_evento where codigo in ('empresa_criada', 'empresa_recusada_restrita') and critico) <> 2 then
    raise exception 'Conferência: tipos de evento'; end if;
end $$;
revoke erp_situacao from current_user;
do $$ begin
  if current_setting('bkm.tirar_erp_sistema', true) = 'sim' then execute format('revoke erp_sistema from %I', current_user); end if;
end $$;
commit;

-- Depois do commit (todas devem dar true)
select has_function_privilege('authenticated', 'api.criar_empresa(text, text, text, text, text)', 'EXECUTE') as tela_na_api,
       not has_function_privilege('anon', 'api.criar_empresa(text, text, text, text, text)', 'EXECUTE') as anon_fora,
       (select pg_get_userbyid(proowner) = 'erp_situacao' from pg_proc where oid = 'erp.criar_empresa(text, text, text, text, text)'::regprocedure) as dono_certo;

-- Para desfazer (antes de criar empresa): drop function api.criar_empresa(text, text, text, text, text),
-- api.posso_criar_empresa(), erp.criar_empresa(text, text, text, text, text), erp.crio_empresa();
-- delete from erp.tipos_evento where codigo in ('empresa_criada', 'empresa_recusada_restrita');
