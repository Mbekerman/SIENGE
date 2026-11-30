-- bkm_dev, 30/nov/2026: poderes de configuração (o master dá a cada pessoa, por tipo, pedir, fazer direto e aprovar;
-- centros, divisões e ligar centro em núcleo passam a usá-los) (migration 20261130000100). Colar inteiro no SQL Editor.
-- Se algo falhar, dá erro e nada fica. O corpo é o da migration (as funções recriadas conferem antes que a versão no banco
-- é a esperada). O script só se dá os papéis donos das funções (sem herdar, só set) durante a transação e os tira antes
-- do commit.
begin;
grant erp_conferencia, erp_acesso, erp_notificacoes to current_user with inherit false, set true;
-- erp_sistema: no bkm_dev o postgres já o tem (set true, inherit false, dado em 17/11). Só dá (e tira no fim) se ainda
-- não tiver; nunca mexe no grant que já existe.
do $$ begin
  if not exists (select 1 from pg_auth_members where roleid = 'erp_sistema'::regrole and member = current_user::regrole and set_option) then
    execute format('grant erp_sistema to %I with inherit false, set true', current_user);
    perform set_config('bkm.tirar_erp_sistema', 'sim', true);
  end if;
end $$;

-- Poderes de configuração (Moises, 28/11/2026: "Quero que o Master possa atribuir poder a um usuário pra ele criar
-- centros, núcleos, divisões, naturezas e etc. Tb poder de aprovação pra isso e pra ligar centro a núcleo"; 30/11:
-- "quero poder liberar pessoas pra criar sem aprovação também"; o TI começa podendo pedir em tudo).
--
-- O master dá a cada pessoa, por tipo (centros, núcleos, divisões, naturezas do plano, ligar centro a núcleo), três
-- marcas: pedir (o pedido espera aprovação), fazer direto (vale na hora, fica registrado e o master é avisado) e aprovar.
-- E diz, por tipo, quantas aprovações o pedido precisa (começa em 1). Regras:
--   - quem pede não aprova; quem ganha acesso com a mudança não aprova; o administrador (o TI) nunca aprova;
--   - sem aprovadores bastantes (fora quem pede e quem ganha acesso), o pedido vai ao master;
--   - o master faz tudo na hora;
--   - a marca "exige aprovação" das regras de acesso deixa de valer para estes tipos (vale o poder);
--   - desligar centro num núcleo continua direto, para quem tem poder de ligar.
-- Tudo passa pelo pedido de acesso (erp.pedir_mudanca_acesso), que já guarda quem pediu, quem ganha acesso, os votos e o
-- histórico; o pedido leva o tipo do poder (tipo_poder) e a aprovação 'poder' (pela lista do tipo) ou 'direto'.
-- Neste passo valem centros, divisões e ligar centro (a tela Centros e divisões). Núcleos e naturezas do plano ganham
-- as marcas agora e o caminho do pedido junto com as telas deles (próximo PR); até lá seguem como estão.
-- O centro de custo deixa de ser gravado direto pelo administrador: criar, renomear, desativar e reativar viram pedido.
--
-- As funções do pedido de acesso, o gatilho de usuários (tg_so_master), o da distribuição de avisos e os dos centros
-- são recriados inteiros, depois de conferir que a versão no banco é a esperada (o mesmo texto vale no bkm_dev).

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
-- 1. Os tipos e o mínimo de aprovações de cada um
-- ---------------------------------------------------------------------------------------------
create table erp.regras_poder (
  tipo   text primary key check (tipo in ('centros','nucleos','divisoes','naturezas','ligar_centro')),
  rotulo text not null,
  ordem  int not null,
  minimo int not null default 1 check (minimo between 1 and 20)
);

-- ---------------------------------------------------------------------------------------------
-- 2. O poder de cada pessoa em cada tipo
-- ---------------------------------------------------------------------------------------------
create table erp.poderes_config (
  user_id uuid not null references erp.usuarios,
  tipo    text not null references erp.regras_poder,
  pedir   boolean not null default false,
  direto  boolean not null default false,
  aprovar boolean not null default false,
  primary key (user_id, tipo),
  check (pedir or direto or aprovar)                         -- sem marca nenhuma, a linha sai
);
create index on erp.poderes_config (tipo) where aprovar;

-- Só o master (pela função erp.definir_poder) e o sistema gravam. O administrador nunca aprova; usuário só da sucessão
-- não recebe poder.
create function erp.tg_poderes_config() returns trigger language plpgsql as $$
begin
  if tg_op = 'TRUNCATE' then raise exception 'Os poderes não se apagam em bloco'; end if;
  if not (erp.sistema() or erp.agindo_como('erp_acesso')) then
    raise exception 'Só o master dá e tira poderes de configuração (tela Poderes de configuração)';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  if tg_table_name = 'regras_poder' then
    if tg_op = 'UPDATE' and (new.tipo <> old.tipo or new.rotulo <> old.rotulo or new.ordem <> old.ordem) and not erp.sistema() then
      raise exception 'Os tipos são fixos; mude só o mínimo de aprovações';
    end if;
    return new;
  end if;
  perform erp.recusar_so_sucessao(new.user_id);
  if new.aprovar then perform erp.recusar_admin_aprovador(new.user_id); end if;
  return new;
end $$;
create trigger t_poderes_config before insert or update or delete on erp.poderes_config
  for each row execute function erp.tg_poderes_config();
create trigger t_regras_poder before insert or update or delete on erp.regras_poder
  for each row execute function erp.tg_poderes_config();
select pg_temp.auditar('poderes_config', 'user_id');
select pg_temp.auditar('regras_poder', 'tipo');

-- O poder de uma pessoa num tipo ('pedir' vale também para quem faz direto). O master tem todos. Usuário inativo ou só da
-- sucessão não tem nenhum. Interna: só os papéis do banco.
create function erp._poder_de(p_user uuid, p_tipo text, p_marca text) returns boolean language sql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
  select p_user is not null
     and exists (select 1 from erp.usuarios u where u.id = p_user and u.ativo and not u.so_sucessao)
     and (exists (select 1 from erp.master m where m.user_id = p_user)
          or exists (select 1 from erp.poderes_config p
                      where p.user_id = p_user and p.tipo = p_tipo
                        and case p_marca when 'pedir' then p.pedir or p.direto
                                         when 'direto' then p.direto
                                         when 'aprovar' then p.aprovar else false end)) $$;
-- O poder de quem está logado (a tela e o RLS usam esta; não recebe a pessoa).
create function erp.tem_poder(p_tipo text, p_marca text) returns boolean language sql stable
  security definer set search_path = erp, pg_catalog, pg_temp as $$
  select erp._poder_de(erp.eu(), p_tipo, p_marca) $$;
-- O tipo de poder que cobre a tabela do pedido de acesso (nulo: não é de poder).
create function erp._tipo_poder(p_tabela text) returns text language sql immutable
  set search_path = erp, pg_catalog, pg_temp as $$
  select case p_tabela when 'centros_custo' then 'centros' when 'divisoes' then 'divisoes' when 'nucleo_centros' then 'ligar_centro' end $$;

-- O master dá ou tira as marcas de uma pessoa num tipo (todas falsas: a linha sai). Fica na auditoria e vira evento
-- crítico.
create function erp.definir_poder(p_pessoa uuid, p_tipo text, p_pedir boolean, p_direto boolean, p_aprovar boolean)
returns void language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_antes jsonb; v_depois jsonb;
begin
  if not erp.sou_master() then raise exception 'Só o master dá e tira poderes de configuração'; end if;
  if not exists (select 1 from erp.regras_poder where tipo = p_tipo) then raise exception 'Tipo de poder inválido: %', p_tipo; end if;
  if not exists (select 1 from erp.usuarios where id = p_pessoa) then raise exception 'Usuário não encontrado'; end if;
  if exists (select 1 from erp.master where user_id = p_pessoa) then raise exception 'O master já pode tudo'; end if;
  select to_jsonb(p) into v_antes from erp.poderes_config p where user_id = p_pessoa and tipo = p_tipo;
  if coalesce(p_pedir, false) or coalesce(p_direto, false) or coalesce(p_aprovar, false) then
    insert into erp.poderes_config (user_id, tipo, pedir, direto, aprovar)
    values (p_pessoa, p_tipo, coalesce(p_pedir, false), coalesce(p_direto, false), coalesce(p_aprovar, false))
    on conflict (user_id, tipo) do update set pedir = excluded.pedir, direto = excluded.direto, aprovar = excluded.aprovar;
    select to_jsonb(p) into v_depois from erp.poderes_config p where user_id = p_pessoa and tipo = p_tipo;
  else
    delete from erp.poderes_config where user_id = p_pessoa and tipo = p_tipo;
  end if;
  if v_antes is distinct from v_depois then
    perform erp.registrar_evento('poder_alterado', 'poderes_config', p_pessoa::text, null, null,
      jsonb_build_object('user_id', p_pessoa, 'tipo_poder', p_tipo, 'antes', v_antes, 'depois', v_depois));
  end if;
end $$;

-- O master muda o mínimo de aprovações de um tipo.
create function erp.definir_minimo_poder(p_tipo text, p_minimo int) returns void language plpgsql
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_antes int;
begin
  if not erp.sou_master() then raise exception 'Só o master define quantas aprovações cada tipo precisa'; end if;
  select minimo into v_antes from erp.regras_poder where tipo = p_tipo for update;
  if v_antes is null then raise exception 'Tipo de poder inválido: %', p_tipo; end if;
  if p_minimo is null or p_minimo < 1 or p_minimo > 20 then raise exception 'O mínimo de aprovações vai de 1 a 20'; end if;
  if p_minimo = v_antes then return; end if;
  update erp.regras_poder set minimo = p_minimo where tipo = p_tipo;
  perform erp.registrar_evento('poder_alterado', 'regras_poder', p_tipo, null, null,
    jsonb_build_object('tipo_poder', p_tipo, 'antes', jsonb_build_object('minimo', v_antes), 'depois', jsonb_build_object('minimo', p_minimo)));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. O pedido leva o tipo do poder
-- ---------------------------------------------------------------------------------------------
alter table erp.mudancas_acesso add column tipo_poder text references erp.regras_poder;
alter table erp.mudancas_acesso drop constraint mudancas_acesso_aprovacao_check;
alter table erp.mudancas_acesso add constraint mudancas_acesso_aprovacao_check
  check (aprovacao in ('nenhuma','delegado','lista','unanime','master','poder','direto'));
-- o pedido de poder sempre diz o tipo, e só ele usa 'poder' e 'direto'
alter table erp.mudancas_acesso add constraint mudancas_acesso_poder_check
  check (aprovacao not in ('poder','direto') or tipo_poder is not null);

-- As naturezas marcadas: só de último nível e ativas, sem repetição (a mesma conferência da tela, agora no pedido).
create function erp._naturezas_marcadas(p jsonb) returns uuid[] language plpgsql stable
  set search_path = erp, pg_catalog, pg_temp as $$
declare v uuid[];
begin
  if jsonb_typeof(p) is distinct from 'array' then raise exception 'As naturezas vão numa lista'; end if;
  select coalesce(array_agg(distinct x::uuid), '{}') into v from jsonb_array_elements_text(p) x where x is not null;
  if exists (select 1 from unnest(v) x where not exists (select 1 from erp.naturezas n where n.id = x)) then
    raise exception 'Natureza não encontrada';
  end if;
  if exists (select 1 from unnest(v) x join erp.naturezas n on n.id = x where not n.ativa or not erp.natureza_folha(n.id)) then
    raise exception 'Só se liberam naturezas ativas do último nível';
  end if;
  return v;
end $$;

-- Avisos do pedido de poder: quem pediu fica sabendo do fim (aplicado, recusado ou superado); o master é avisado (crítico)
-- de toda mudança aplicada por poder que ele não fez.
create function erp._evento_poder(p_id uuid) returns void language plpgsql
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare m erp.mudancas_acesso; v_master uuid := (select user_id from erp.master);
begin
  select * into m from erp.mudancas_acesso where id = p_id;
  if m.tipo_poder is null or m.pedida_por = v_master then return; end if;
  if m.aprovacao in ('poder','master') and m.situacao in ('aplicada','recusada','obsoleta') then
    perform erp.registrar_evento('poder_encerrado', m.tabela, m.id::text, null, null,
      jsonb_build_object('mudanca_id', m.id, 'tipo_poder', m.tipo_poder, 'operacao', m.operacao, 'situacao', m.situacao,
                         'dados', m.dados, 'pedida_por', m.pedida_por));
  end if;
  if m.situacao = 'aplicada' then
    perform erp.registrar_evento('poder_aplicado', m.tabela, m.id::text, null, null,
      jsonb_build_object('mudanca_id', m.id, 'tipo_poder', m.tipo_poder, 'operacao', m.operacao, 'aprovacao', m.aprovacao,
                         'dados', m.dados, 'antes', m.antes, 'motivo', m.motivo, 'pedida_por', m.pedida_por));
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. A linha atual e quem ganha acesso: o centro de custo entra
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp._linha_acesso(text, jsonb)', '46255dc86aca3cee9d25729e68584b0d', $f$
create or replace function erp._linha_acesso(p_tabela text, d jsonb) returns jsonb language plpgsql stable as $$
begin
  return case p_tabela
    when 'perfis_modelo' then (select to_jsonb(t) from erp.perfis_modelo t where id = (d->>'id')::uuid)
    when 'perfil_centros' then (select to_jsonb(t) from erp.perfil_centros t where perfil_id = (d->>'perfil_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid)
    when 'perfil_centro_divisoes' then (select to_jsonb(t) from erp.perfil_centro_divisoes t where perfil_id = (d->>'perfil_id')::uuid and divisao_id = (d->>'divisao_id')::uuid)
    when 'perfil_naturezas' then (select to_jsonb(t) from erp.perfil_naturezas t where perfil_id = (d->>'perfil_id')::uuid and natureza_id = (d->>'natureza_id')::uuid)
    when 'atribuicoes' then (select to_jsonb(t) from erp.atribuicoes t where id = (d->>'id')::uuid)
    when 'atribuicao_tipos' then (select to_jsonb(t) from erp.atribuicao_tipos t where atribuicao_id = (d->>'atribuicao_id')::uuid and tipo_nucleo = d->>'tipo_nucleo')
    when 'atribuicao_nucleos' then (select to_jsonb(t) from erp.atribuicao_nucleos t where atribuicao_id = (d->>'atribuicao_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid)
    when 'excecoes_centro' then (select to_jsonb(t) from erp.excecoes_centro t where user_id = (d->>'user_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid)
    when 'excecoes_divisao' then (select to_jsonb(t) from erp.excecoes_divisao t where user_id = (d->>'user_id')::uuid and nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and divisao_id = (d->>'divisao_id')::uuid)
    when 'excecoes_natureza' then (select to_jsonb(t) from erp.excecoes_natureza t where id = (d->>'id')::uuid)
    when 'centro_diretores' then (select to_jsonb(t) from erp.centro_diretores t where centro_custo_id = (d->>'centro_custo_id')::uuid and user_id = (d->>'user_id')::uuid)
    when 'centro_aprovadores' then (select to_jsonb(t) from erp.centro_aprovadores t where centro_custo_id = (d->>'centro_custo_id')::uuid and user_id = (d->>'user_id')::uuid)
    when 'listas_financeiro' then (select to_jsonb(t) from erp.listas_financeiro t where lista = d->>'lista' and user_id = (d->>'user_id')::uuid)
    when 'tipos_nucleo' then (select to_jsonb(t) from erp.tipos_nucleo t where codigo = d->>'codigo')
    when 'divisoes' then (select jsonb_build_object('id', id, 'centro_custo_id', centro_custo_id, 'mae_id', mae_id, 'nome', nome, 'ativa', ativa) from erp.divisoes where id = (d->>'id')::uuid)
    when 'nucleo_centros' then (select to_jsonb(t) from erp.nucleo_centros t where nucleo_economico_id = (d->>'nucleo_economico_id')::uuid and centro_custo_id = (d->>'centro_custo_id')::uuid)
    when 'centros_custo' then (select jsonb_build_object('id', id, 'nome', nome, 'ativo', ativo) from erp.centros_custo where id = (d->>'id')::uuid)
    when 'aprovadores_acesso' then (select to_jsonb(t) from erp.aprovadores_acesso t where user_id = (d->>'user_id')::uuid)
    when 'regra_acesso' then (select to_jsonb(t) from erp.regra_acesso t)
    when 'naturezas' then (select jsonb_build_object('id', id, 'mae_id', mae_id, 'restrita', restrita) from erp.naturezas where id = (d->>'id')::uuid)
    when 'nucleos_economicos' then (select jsonb_build_object('id', id, 'tipo', tipo) from erp.nucleos_economicos where id = (d->>'id')::uuid)
    when 'usuarios' then (select jsonb_build_object('id', id, 'papel', papel, 'contador', contador, 'ativo', ativo, 'ativado_em', ativado_em) from erp.usuarios where id = (d->>'id')::uuid)
  end;
end $$;
$f$);

select pg_temp.recriar('erp._beneficiarios_acesso(text, jsonb, jsonb)', '1d10ad67bf7c833b98c70bbce27698f9', $f$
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
                        where centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid and nivel <> 'nenhum');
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

-- ---------------------------------------------------------------------------------------------
-- 5. O pedido: quem pede e quem aprova, pelo poder nos tipos de poder
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.pedir_mudanca_acesso(text, text, jsonb, text)', 'bc93df2240642ec1e5f0ff014fda9d93', $f$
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
                                        where k not in ('id','nome','ativa') and not (p_operacao = 'incluir' and k in ('centro_custo_id','mae_id','naturezas','copiar_de'))) then
    raise exception 'O pedido de divisão só cria (centro, nível de cima, nome e naturezas), renomeia e desativa';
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

-- ---------------------------------------------------------------------------------------------
-- 6. Aplicar: o centro de custo entra; o pedido de poder confere de novo o que pode ter mudado
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp._aplicar_mudanca_acesso(uuid)', 'b5a5669380da23b564eb51eba99ebf98', $f$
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
-- 7. Decidir: no pedido de poder, decide quem tem o poder de aprovar no tipo
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.decidir_mudanca_acesso(uuid, boolean, text)', '967f3e2f4ab0af19f68a7d312daa0eea', $f$
create or replace function erp.decidir_mudanca_acesso(p_id uuid, p_aprova boolean, p_justificativa text default null) returns text
  language plpgsql security definer set search_path = erp, pg_catalog, pg_temp as $$
declare v_eu uuid := erp.eu(); m erp.mudancas_acesso; v_sim int; v_master boolean := erp.sou_master(); v_benef uuid[];
begin
  select * into m from erp.mudancas_acesso where id = p_id for update;
  if m.id is null then raise exception 'Pedido de acesso não encontrado'; end if;
  if m.situacao <> 'pendente' then raise exception 'O pedido de acesso já está %', m.situacao; end if;
  -- o master decide qualquer pedido; os outros, pelo tipo de aprovação do pedido
  if v_master then
    null;
  elsif m.aprovacao = 'master' then
    raise exception 'Só o master decide este pedido';
  elsif m.aprovacao = 'poder' then
    if not erp._poder_de(v_eu, m.tipo_poder, 'aprovar') then
      raise exception 'Só quem tem o poder de aprovar % decide este pedido', (select lower(rotulo) from erp.regras_poder where tipo = m.tipo_poder);
    end if;
  elsif m.aprovacao = 'delegado' then
    if not exists (select 1 from erp.delegados_acesso a join erp.usuarios u on u.id = a.user_id and u.ativo and not u.so_sucessao
                    where a.user_id = v_eu) then
      raise exception 'Só um delegado do master decide este pedido';
    end if;
  elsif not exists (select 1 from erp.aprovadores_acesso a join erp.usuarios u on u.id = a.user_id and u.ativo where a.user_id = v_eu) then
    raise exception 'Só um aprovador de acesso decide o pedido';
  end if;
  if v_eu = m.pedida_por then raise exception 'Quem pediu a mudança de acesso não a aprova'; end if;
  v_benef := m.beneficiarios || erp._beneficiarios_acesso(m.tabela, m.dados, m.antes);
  -- no pedido de poder o master decide mesmo ganhando acesso (é a ele que o pedido cai sem aprovadores)
  if v_eu = any (v_benef) and not (v_master and m.tipo_poder is not null) then
    raise exception 'Quem ganha acesso com a mudança não a aprova';
  end if;
  if not p_aprova and length(trim(coalesce(p_justificativa, ''))) = 0 then
    raise exception 'Recusar o pedido de acesso precisa de justificativa';
  end if;
  insert into erp.mudanca_acesso_votos (mudanca_id, user_id, aprova, justificativa) values (p_id, v_eu, p_aprova, p_justificativa);
  if not p_aprova then
    update erp.mudancas_acesso set situacao = 'recusada', encerrada_em = clock_timestamp() where id = p_id;
    perform erp._evento_poder(p_id);
    return 'recusada';
  end if;
  if v_master or m.aprovacao in ('master','delegado') then     -- um voto basta
    perform erp._aplicar_mudanca_acesso(p_id);
    return (select situacao from erp.mudancas_acesso where id = p_id);
  end if;
  if m.aprovacao = 'poder' then
    -- conta só quem ainda tem o poder de aprovar no tipo, ativo, e não ganha acesso com a mudança
    select count(*) into v_sim from erp.mudanca_acesso_votos v
     where v.mudanca_id = p_id and v.aprova and erp._poder_de(v.user_id, m.tipo_poder, 'aprovar')
       and v.user_id <> all (v_benef) and v.user_id <> m.pedida_por;
  else
    -- lista: conta só quem ainda é aprovador ativo
    select count(*) into v_sim from erp.mudanca_acesso_votos v
      join erp.aprovadores_acesso a on a.user_id = v.user_id join erp.usuarios u on u.id = v.user_id and u.ativo
     where v.mudanca_id = p_id and v.aprova;
  end if;
  if v_sim >= m.minimo then
    perform erp._aplicar_mudanca_acesso(p_id);
    return (select situacao from erp.mudancas_acesso where id = p_id);
  end if;
  return 'pendente';
end $$;
$f$);

-- ---------------------------------------------------------------------------------------------
-- 8. Centro de custo e ligação no núcleo: só pelo pedido (ou o master, ou o sistema)
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.tg_centro_custo()', 'ecf1ed466f0c20d4efaaae7a9bb2bc16', $f$
create or replace function erp.tg_centro_custo() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE', 'TRUNCATE') then raise exception 'Centro de custo não se apaga; desative'; end if;
  -- criar, renomear, desativar e reativar: pelo pedido de poder (Moises, 28/11/2026)
  if not (erp.sistema() or erp.agindo_como('erp_acesso') or erp.sou_master()) then
    raise exception 'Centro de custo muda só pelo pedido (poder de centros de custo, erp.pedir_mudanca_acesso)';
  end if;
  new.nome := trim(new.nome);
  if length(new.nome) = 0 then raise exception 'Diga o nome do centro de custo'; end if;
  if length(new.nome) > 60 then raise exception 'O nome do centro de custo tem até 60 caracteres'; end if;
  return new;
end $$;
$f$);

select pg_temp.recriar('erp.tg_nucleo_centros()', 'e106dc175a4da7240106398b9839c3be', $f$
create or replace function erp.tg_nucleo_centros() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE', 'TRUNCATE') then raise exception 'Não se apaga o vínculo; desligue o centro de custo no núcleo'; end if;
  if tg_op = 'UPDATE' and (new.nucleo_economico_id <> old.nucleo_economico_id or new.centro_custo_id <> old.centro_custo_id) then
    raise exception 'O vínculo não muda de núcleo nem de centro; desligue este e ligue outro';
  end if;
  if erp.sistema() or erp.agindo_como('erp_acesso') or erp.sou_master() then return new; end if;
  if new.ligado and (tg_op = 'INSERT' or not old.ligado) then
    raise exception 'Ligar centro de custo num núcleo libera lançamento: só por pedido aprovado (erp.pedir_mudanca_acesso)';
  end if;
  -- desligar é direto, para quem tem o poder de ligar centro em núcleo (Moises, 28/11/2026)
  if not erp.tem_poder('ligar_centro', 'pedir') then
    raise exception 'Desligar centro de custo num núcleo: só quem tem o poder de ligar centro em núcleo';
  end if;
  return new;
end $$;
$f$);

-- O que o administrador gravava direto passa a ser do pedido: tira a escrita do RLS (fica a do master, que faz tudo, e
-- o desligar de quem tem o poder de ligar).
drop policy perfil_inclui on erp.centros_custo;
drop policy perfil_altera on erp.centros_custo;
drop policy perfil_apaga on erp.centros_custo;
create policy perfil_inclui on erp.centros_custo for insert to authenticated with check (erp.sou_master());
create policy perfil_altera on erp.centros_custo for update to authenticated using (erp.sou_master()) with check (erp.sou_master());
create policy perfil_apaga on erp.centros_custo for delete to authenticated using (erp.sou_master());
drop policy perfil_inclui on erp.nucleo_centros;
drop policy perfil_altera on erp.nucleo_centros;
drop policy perfil_apaga on erp.nucleo_centros;
create policy perfil_inclui on erp.nucleo_centros for insert to authenticated with check (erp.sou_master());
create policy perfil_altera on erp.nucleo_centros for update to authenticated
  using (erp.sou_master() or erp.tem_poder('ligar_centro', 'pedir')) with check (erp.sou_master() or erp.tem_poder('ligar_centro', 'pedir'));
create policy perfil_apaga on erp.nucleo_centros for delete to authenticated using (erp.sou_master());

-- ---------------------------------------------------------------------------------------------
-- 9. O administrador não aprova: quem tem o poder de aprovar não vira administrador
-- ---------------------------------------------------------------------------------------------
select pg_temp.recriar('erp.tg_so_master()', 'efabc01a39ec90e87958c68484ea994f', $f$
create or replace function erp.tg_so_master() returns trigger language plpgsql as $$
begin
  if tg_table_name = 'delegados_acesso' and tg_op <> 'DELETE' then perform erp.recusar_so_sucessao(new.user_id); end if;
  if tg_table_name = 'usuarios' and tg_op <> 'DELETE' then
    -- a data da primeira ativação nasce sozinha e não muda
    if new.ativo and (tg_op = 'INSERT' or (not old.ativo and old.ativado_em is null)) then
      new.ativado_em := clock_timestamp();
    elsif tg_op = 'INSERT' then
      new.ativado_em := null;
    elsif new.ativado_em is distinct from old.ativado_em then
      raise exception 'A data de ativação do usuário não muda';
    end if;
  end if;
  if not (erp.sistema() or erp.sou_master()) then
    if tg_table_name = 'usuarios' then
      if tg_op = 'DELETE' then raise exception 'Só o master apaga usuário'; end if;
      if new.administrador or (tg_op = 'UPDATE' and old.administrador) then
        raise exception 'Só o master cria e administra os administradores';
      end if;
      if new.so_sucessao or (tg_op = 'UPDATE' and old.so_sucessao) then
        raise exception 'Só o master cria e muda usuário de sucessão';
      end if;
      -- a única exceção: o pedido aprovado ativa o usuário novo (nunca ativado)
      if tg_op = 'UPDATE' and (new.login_id <> old.login_id or new.ativo <> old.ativo)
         and not (erp.agindo_como('erp_acesso') and new.login_id = old.login_id
                  and new.ativo and not old.ativo and old.ativado_em is null) then
        raise exception 'Só o master muda o login ou a situação de um usuário';
      end if;
      -- usuário novo nasce sem papel; o papel e o contador vêm pelo pedido aprovado
      if tg_op = 'INSERT' and (new.papel <> 'leitura' or new.contador) then
        raise exception 'Usuário novo nasce como leitura; papel e contador só por pedido aprovado (erp.pedir_mudanca_acesso)';
      end if;
      -- e inativo: o login novo só passa a valer quando o master ativa (S-086)
      if tg_op = 'INSERT' and new.ativo then
        raise exception 'Usuário novo nasce inativo; só o master ativa';
      end if;
      if tg_op = 'UPDATE' and (new.papel <> old.papel or new.contador <> old.contador) and not erp.agindo_como('erp_acesso') then
        raise exception 'Papel e contador só mudam por pedido aprovado (erp.pedir_mudanca_acesso)';
      end if;
      return new;
    end if;
    if tg_table_name = 'grupo_sucessao' then raise exception 'Só o master define o grupo de sucessão'; end if;
    raise exception 'Só o master define os delegados';
  end if;
  -- o administrador é o TI: não aprova nada (Moises, 14/11/2026), nem quando o master o cria
  if tg_table_name <> 'usuarios' or tg_op = 'DELETE' then return coalesce(new, old); end if;
  if new.administrador and (tg_op = 'INSERT' or not old.administrador)
     and (exists (select 1 from erp.listas_financeiro where user_id = new.id)
          or exists (select 1 from erp.centro_aprovadores where user_id = new.id)
          or exists (select 1 from erp.centro_diretores where user_id = new.id)
          or exists (select 1 from erp.aprovadores_acesso where user_id = new.id)
          or exists (select 1 from erp.poderes_config where user_id = new.id and aprovar)
          or exists (select 1 from erp.grupo_sucessao where user_id = new.id)) then
    raise exception 'Administrador não aprova nada no ERP: tire a pessoa das listas de aprovação antes';
  end if;
  return coalesce(new, old);
end $$;
$f$);

-- ---------------------------------------------------------------------------------------------
-- 10. Avisos: quem tem o poder de aprovar no tipo recebe o pedido
-- ---------------------------------------------------------------------------------------------
alter table erp.regras_notificacao drop constraint regras_notificacao_destino_check;
alter table erp.regras_notificacao add constraint regras_notificacao_destino_check
  check (destino in ('pessoa','papel','lista','gestor_centro','diretores_centro','quem_pediu','aprovadores_config',
                     'aprovadores_poder','administradores','master'));

select pg_temp.recriar('erp.tg_distribuir_evento()', '743526bd0d478a3aa3bef3cf42d0c661', $f$
create or replace function erp.tg_distribuir_evento() returns trigger language plpgsql
  security definer set search_path = erp, pg_catalog, pg_temp as $$
declare t erp.tipos_evento; v_detalhe text; v_pediu uuid; r record; v_id bigint; v_div uuid[]; v_pj boolean;
begin
  select * into t from erp.tipos_evento where codigo = new.tipo;
  v_div := erp._divisoes_evento(new.centro_id, new.dados);
  v_pj := erp.registro_pj(new.tabela, new.registro);
  begin v_pediu := (new.dados->>'pedida_por')::uuid; exception when others then v_pediu := null; end;
  -- o motivo, sem os dados do evento
  v_detalhe := concat_ws(' · ',
    case when new.tipo = 'alcada_falta_aprovadores'
           or (coalesce((new.dados->>'falta_aprovadores')::boolean, false)
               and new.tabela not in ('regras_notificacao','tipos_evento'))
         then 'Veio para você por falta de aprovadores mínimos qualificados' end,
    case when new.tipo <> 'alcada_falta_aprovadores' and nullif(trim(new.dados->>'motivo'), '') is not null
         then 'Motivo: ' || (new.dados->>'motivo') end);

  for r in
    with destinos as (
      select d.user_id, g.email, g.whatsapp
        from erp.regras_notificacao g
        cross join lateral (
          select g.user_id where g.destino = 'pessoa'
          union select u.id from erp.usuarios u where g.destino = 'papel' and u.papel = g.papel
          union select l.user_id from erp.listas_financeiro l where g.destino = 'lista' and l.lista = g.lista
          union select a.user_id from erp.centro_aprovadores a where g.destino = 'gestor_centro' and a.centro_custo_id = new.centro_id
          union select a.user_id from erp.centro_diretores a where g.destino = 'diretores_centro' and a.centro_custo_id = new.centro_id
          union select v_pediu where g.destino = 'quem_pediu'
          union select a.user_id from erp.aprovadores_config a where g.destino = 'aprovadores_config' and a.tabela = new.tabela
          -- o pedido que vai ao master: quem aprova é ele
          union select m.user_id from erp.master m where g.destino = 'aprovadores_config' and new.dados->>'aprovacao' = 'master'
          -- pedido de poder de configuração: quem tem o poder de aprovar no tipo (menos quem ganha acesso), ou o master
          union select p.user_id from erp.poderes_config p
                 where g.destino = 'aprovadores_poder' and new.dados->>'aprovacao' = 'poder' and p.aprovar
                   and p.tipo = new.dados->>'tipo_poder'
                   and not coalesce(new.dados->'beneficiarios' ? p.user_id::text, false)
          union select m.user_id from erp.master m where g.destino = 'aprovadores_poder' and new.dados->>'aprovacao' = 'master'
          union select u.id from erp.usuarios u where g.destino = 'administradores' and u.administrador
          union select m.user_id from erp.master m where g.destino = 'master') d(user_id)
       where g.tipo = new.tipo and g.ativa
         and (g.nucleo_id is null or g.nucleo_id = new.nucleo_id)
         and (g.centro_id is null or g.centro_id = new.centro_id)
      union all
      -- crítico: o master sempre, por e-mail e WhatsApp
      select m.user_id, true, true from erp.master m where t.critico)
    select d.user_id,
           bool_or(d.email) or t.critico as email,          -- crítico não sai do e-mail
           bool_or(d.whatsapp) as whatsapp
      from destinos d join erp.usuarios u on u.id = d.user_id and u.ativo and not u.so_sucessao
     where d.user_id is distinct from new.por                -- quem agiu não é avisado do que fez
       -- título ou previsão PJ: só quem vê o PJ (Moises, 18/11/2026)
       and (not v_pj or erp.ve_pj(d.user_id))
       and (v_pj
            or case when cardinality(v_div) = 0 then erp._ve_evento(d.user_id, new.nucleo_id, new.centro_id)
                    else exists (select 1 from unnest(v_div) x(div) where erp._ve_evento(d.user_id, new.nucleo_id, new.centro_id, x.div)) end)
     group by d.user_id
  loop
    insert into erp.notificacoes (evento_id, user_id, tipo, critico, titulo, detalhe)
    values (new.id, r.user_id, new.tipo, t.critico, t.rotulo, nullif(v_detalhe, ''))
    returning id into v_id;
    insert into erp.envios_notificacao (notificacao_id, canal)
    select v_id, c.canal from (values ('email', r.email), ('whatsapp', r.whatsapp)) c(canal, liga)
     where c.liga
       and (c.canal = 'email' and t.critico
            or not exists (select 1 from erp.preferencias_notificacao p
                            where p.user_id = r.user_id and p.tipo = new.tipo and p.canal = c.canal));
  end loop;
  return null;
end $$;
$f$);

-- ---------------------------------------------------------------------------------------------
-- 11. Quem vê o quê
-- ---------------------------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['poderes_config','regras_poder'] loop
    execute format('revoke all on erp.%I from public', t);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke all on erp.%I from anon', t); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke all on erp.%I from service_role', t); end if;
    execute format('revoke all on erp.%I from authenticated', t);
    execute format('alter table erp.%I enable row level security', t);
    execute format('alter table erp.%I force row level security', t);
    execute format('create policy sistema on erp.%I using (erp.sistema()) with check (erp.sistema())', t);
    execute format('create policy conferencia on erp.%I for select to erp_conferencia using (true)', t);
    execute format('create policy operacao on erp.%I to erp_situacao, erp_reclassificacao, erp_acesso using (true) with check (true)', t);
    execute format('create trigger t_nao_trunca before truncate on erp.%I for each statement execute function erp.tg_recusa_truncate()', t);
    execute format('grant select, insert, update, delete on erp.%I to erp_sistema, erp_situacao, erp_reclassificacao, erp_acesso', t);
    execute format('grant select on erp.%I to erp_conferencia', t);
  end loop;
end $$;
-- o sino lê quem aprova cada tipo
create policy notificacoes on erp.poderes_config for select to erp_notificacoes using (erp.agindo_como('erp_notificacoes'));
grant select on erp.poderes_config to erp_notificacoes;
-- a pessoa lê os próprios poderes; o master, os de todos; os tipos e mínimos, todo membro
create policy perfil_le on erp.poderes_config for select to authenticated using (erp.membro() and (erp.sou_master() or user_id = erp.eu()));
create policy perfil_le on erp.regras_poder for select to authenticated using (erp.membro());
grant select on erp.poderes_config, erp.regras_poder to authenticated;
-- quem tem o poder de aprovar no tipo vê os pedidos daquele tipo (sem alargar o "gere acesso")
drop policy perfil_le on erp.mudancas_acesso;
create policy perfil_le on erp.mudancas_acesso for select to authenticated
  using (erp.gere_acesso() or (erp.membro() and (pedida_por = erp.eu() or erp.eu() = any (beneficiarios)
                                                  or (tipo_poder is not null and erp.tem_poder(tipo_poder, 'aprovar')))));

-- as funções novas: os papéis do banco; o logado só as que conferem quem chama ou olham só a ele
do $$
declare f regprocedure;
begin
  foreach f in array array['erp.tg_poderes_config()'::regprocedure, 'erp._poder_de(uuid, text, text)'::regprocedure,
                           'erp.tem_poder(text, text)'::regprocedure, 'erp._tipo_poder(text)'::regprocedure,
                           'erp.definir_poder(uuid, text, boolean, boolean, boolean)'::regprocedure,
                           'erp.definir_minimo_poder(text, integer)'::regprocedure,
                           'erp._naturezas_marcadas(jsonb)'::regprocedure, 'erp._evento_poder(uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    execute format('revoke execute on function %s from authenticated', f);
    execute format('grant execute on function %s to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso', f);
  end loop;
end $$;
grant execute on function erp.tem_poder(text, text), erp.definir_poder(uuid, text, boolean, boolean, boolean),
  erp.definir_minimo_poder(text, integer) to authenticated;
-- donos: a leitura do poder (erp_conferencia lê tudo); gravar e avisar (erp_acesso)
select pg_temp.dono('erp._poder_de(uuid, text, text)', 'erp_conferencia');
select pg_temp.dono('erp.tem_poder(text, text)', 'erp_conferencia');
select pg_temp.dono('erp.definir_poder(uuid, text, boolean, boolean, boolean)', 'erp_acesso');
select pg_temp.dono('erp.definir_minimo_poder(text, integer)', 'erp_acesso');
select pg_temp.dono('erp._evento_poder(uuid)', 'erp_acesso');

-- ---------------------------------------------------------------------------------------------
-- 12. Carga: tipos, avisos e os poderes iniciais (gravados como o sistema)
-- ---------------------------------------------------------------------------------------------
do $$ begin
  set local role erp_sistema;
  insert into erp.regras_poder (tipo, rotulo, ordem, minimo) values
    ('centros', 'Centros de custo', 1, 1),
    ('nucleos', 'Núcleos econômicos', 2, 1),
    ('divisoes', 'Divisões', 3, (select minimo from erp.regra_acesso)),
    ('naturezas', 'Naturezas do plano', 4, 1),
    ('ligar_centro', 'Ligar centro em núcleo', 5, (select minimo from erp.regra_acesso));
  insert into erp.tipos_evento (codigo, rotulo, modulo, critico) values
    ('poder_pedido', 'Pedido de mudança em centros, núcleos, divisões ou naturezas para aprovar', 'acesso', false),
    ('poder_encerrado', 'Seu pedido de centro, núcleo, divisão ou natureza foi aplicado, recusado ou superado', 'acesso', false),
    ('poder_aplicado', 'Mudança feita com poder de configuração', 'acesso', true),
    ('poder_alterado', 'Poderes de configuração alterados', 'acesso', true);
  insert into erp.regras_notificacao (tipo, destino) values
    ('poder_pedido', 'aprovadores_poder'),
    ('poder_encerrado', 'quem_pediu');
  -- o TI (administrador) começa podendo pedir em tudo (Moises, 30/11/2026: não muda o que ele já faz)
  insert into erp.poderes_config (user_id, tipo, pedir)
  select u.id, r.tipo, true from erp.usuarios u cross join erp.regras_poder r
   where u.administrador and u.ativo and not u.so_sucessao
     and not exists (select 1 from erp.master m where m.user_id = u.id);
  -- quem aprova divisões e ligação de centro hoje (a lista de aprovadores de acesso) continua aprovando
  insert into erp.poderes_config (user_id, tipo, aprovar)
  select a.user_id, r.tipo, true from erp.aprovadores_acesso a join erp.usuarios u on u.id = a.user_id
    cross join erp.regras_poder r
   where r.tipo in ('divisoes','ligar_centro') and u.ativo and not u.so_sucessao and not u.administrador
     and not exists (select 1 from erp.master m where m.user_id = u.id)
  on conflict (user_id, tipo) do update set aprovar = true;
  reset role;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 13. API das telas (SECURITY INVOKER: valem o RLS e as conferências do banco)
-- ---------------------------------------------------------------------------------------------
-- Tela Poderes de configuração (só o master): os tipos com o mínimo, e cada pessoa com as marcas de cada tipo.
create function api.poderes() returns jsonb language plpgsql stable security invoker
set search_path = pg_catalog, pg_temp as $$
begin
  if not erp.sou_master() then raise exception 'Só o master vê e dá poderes de configuração'; end if;
  return jsonb_build_object(
    'tipos', coalesce((select jsonb_agg(jsonb_build_object('tipo', r.tipo, 'rotulo', r.rotulo, 'minimo', r.minimo,
        'aprovadores', (select count(*) from erp.poderes_config p join erp.usuarios u on u.id = p.user_id
                         where p.tipo = r.tipo and p.aprovar and u.ativo and not u.so_sucessao),
        -- núcleos e naturezas do plano: as marcas já se dão, e passam a valer com as telas deles
        'em_uso', r.tipo in ('centros','divisoes','ligar_centro')) order by r.ordem) from erp.regras_poder r), '[]'::jsonb),
    'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'nome', u.nome, 'papel', u.papel, 'ativo', u.ativo,
        'administrador', u.administrador,
        'poderes', coalesce((select jsonb_object_agg(p.tipo, jsonb_build_object('pedir', p.pedir, 'direto', p.direto, 'aprovar', p.aprovar))
                               from erp.poderes_config p where p.user_id = u.id), '{}'::jsonb))
        order by not u.ativo, u.nome)
        from erp.usuarios u where not u.so_sucessao and not exists (select 1 from erp.master m where m.user_id = u.id)), '[]'::jsonb));
end $$;

create function api.salvar_poder(p_pessoa uuid, p_tipo text, p_pedir boolean, p_direto boolean, p_aprovar boolean) returns void
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
begin
  perform erp.definir_poder(p_pessoa, p_tipo, p_pedir, p_direto, p_aprovar);
end $$;

create function api.salvar_minimo_poder(p_tipo text, p_minimo int) returns void
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
begin
  perform erp.definir_minimo_poder(p_tipo, p_minimo);
end $$;

-- Tela Centros e divisões: o que a pessoa pode, por tipo, e os pedidos que ela vê (inclusive os de centro novo).
create or replace function api.centros_arvore() returns jsonb language sql stable security invoker
set search_path = pg_catalog, pg_temp as $$
  select case when erp.membro() then jsonb_build_object(
    'pode', jsonb_build_object(
      'centro', jsonb_build_object('pedir', erp.tem_poder('centros', 'pedir'), 'direto', erp.tem_poder('centros', 'direto')),
      'divisao', jsonb_build_object('pedir', erp.tem_poder('divisoes', 'pedir'), 'direto', erp.tem_poder('divisoes', 'direto')),
      'ligar', jsonb_build_object('pedir', erp.tem_poder('ligar_centro', 'pedir'), 'direto', erp.tem_poder('ligar_centro', 'direto')),
      'naturezas', erp.sou_admin() or erp.financeiro(),            -- liga e desliga na hora, e salva modelo
      'master', erp.sou_master()),
    'centros', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'nome', c.nome, 'ativo', c.ativo,
        'nucleos', coalesce((select jsonb_agg(nc.nucleo_economico_id) from erp.nucleo_centros nc
                              where nc.centro_custo_id = c.id and nc.ligado), '[]'::jsonb),
        'naturezas', coalesce((select jsonb_agg(l.natureza_id) from erp.naturezas_liberadas l
                                where l.centro_custo_id = c.id and l.divisao_id is null), '[]'::jsonb))
        order by c.nome) from erp.centros_custo c), '[]'::jsonb),
    'divisoes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', d.id, 'centro', d.centro_custo_id, 'mae', d.mae_id, 'nome', d.nome, 'ativa', d.ativa, 'nivel', d.nivel,
        'naturezas', coalesce((select jsonb_agg(l.natureza_id) from erp.naturezas_liberadas l
                                where l.centro_custo_id = d.centro_custo_id and l.divisao_id = d.id), '[]'::jsonb))
        order by d.nivel, d.nome) from erp.divisoes d), '[]'::jsonb),
    -- os pedidos pendentes de centro, divisão e ligação que a pessoa vê (o RLS de mudancas_acesso: quem pediu, quem
    -- gere acesso e quem tem o poder de aprovar no tipo)
    'pedidos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'tabela', m.tabela, 'operacao', m.operacao, 'dados', m.dados, 'antes', m.antes, 'motivo', m.motivo,
        'pedida_por', (select u.nome from erp.usuarios u where u.id = m.pedida_por), 'meu', m.pedida_por = erp.eu(),
        'pedida_em', m.pedida_em, 'minimo', m.minimo, 'aprovacao', m.aprovacao,
        'votos', (select count(*) from erp.mudanca_acesso_votos v where v.mudanca_id = m.id and v.aprova),
        'posso_decidir', m.pedida_por is distinct from erp.eu()
            and not exists (select 1 from erp.mudanca_acesso_votos v where v.mudanca_id = m.id and v.user_id = erp.eu())
            and (erp.sou_master()
                 or (m.aprovacao = 'poder' and erp.tem_poder(m.tipo_poder, 'aprovar') and not (erp.eu() = any (m.beneficiarios)))
                 or (m.aprovacao in ('lista', 'unanime') and exists (select 1 from erp.aprovadores_acesso a where a.user_id = erp.eu()))
                 or (m.aprovacao = 'delegado' and exists (select 1 from erp.delegados_acesso a where a.user_id = erp.eu()))))
        order by m.pedida_em)
        from erp.mudancas_acesso m where m.tabela in ('divisoes', 'nucleo_centros', 'centros_custo') and m.situacao = 'pendente'), '[]'::jsonb),
    'nucleos', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'nome', n.nome,
        'empresa', (select coalesce(e.apelido, p.nome) from erp.empresas e join erp.pessoas p on p.id = e.pessoa_id where e.id = n.empresa_id))
        order by n.nome) from erp.nucleos_economicos n where n.ativo), '[]'::jsonb),
    'naturezas', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'mae', v.mae_id, 'nome', v.nome, 'codigo', v.codigo,
        'caminho', v.caminho, 'folha', v.folha, 'ativa', v.ativa, 'nivel', v.nivel) order by v.ordem_caminho, v.nome)
        from erp.v_naturezas v), '[]'::jsonb),
    'modelos', coalesce((select jsonb_agg(jsonb_build_object('id', mo.id, 'nome', mo.nome,
        'naturezas', coalesce((select jsonb_agg(mn.natureza_id) from erp.modelo_naturezas mn where mn.modelo_id = mo.id), '[]'::jsonb))
        order by mo.nome) from erp.modelos_naturezas mo where mo.ativo), '[]'::jsonb))
  end $$;

-- O centro novo, pelo pedido: com o poder de fazer direto (ou o master) nasce na hora e já pede a ligação nos núcleos
-- marcados; senão espera a aprovação, e os núcleos se ligam depois. Devolve o pedido, a situação e o centro.
drop function api.criar_centro(text, uuid[], uuid[], text);
create function api.criar_centro(p_nome text, p_naturezas uuid[], p_nucleos uuid[], p_motivo text default null) returns jsonb
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_sit text; v_centro uuid; v_n uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  v_id := erp.pedir_mudanca_acesso('centros_custo', 'incluir',
            jsonb_build_object('nome', coalesce(p_nome, ''), 'naturezas', to_jsonb(coalesce(p_naturezas, '{}'::uuid[]))),
            coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  select situacao, (dados->>'id')::uuid into v_sit, v_centro from erp.mudancas_acesso where id = v_id;
  if exists (select 1 from unnest(coalesce(p_nucleos, '{}')) x where x is not null) then
    if v_sit <> 'aplicada' then
      raise exception 'O centro novo espera aprovação: ligue-o nos núcleos depois que ele for aprovado';
    end if;
    for v_n in select distinct x from unnest(p_nucleos) x where x is not null loop
      perform api.ligar_centro(v_centro, v_n, true, p_motivo);
    end loop;
  end if;
  return jsonb_build_object('pedido', v_id, 'situacao', v_sit, 'centro', v_centro);
end $$;

-- Renomeia, desativa ou reativa o centro (nulo = não muda), pelo pedido. Devolve 'aplicada' ou 'pendente'.
drop function api.alterar_centro(uuid, text, boolean);
create function api.alterar_centro(p_centro uuid, p_nome text, p_ativo boolean, p_motivo text default null) returns text
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  v_id := erp.pedir_mudanca_acesso('centros_custo', 'alterar',
            jsonb_strip_nulls(jsonb_build_object('id', p_centro, 'nome', p_nome, 'ativo', p_ativo)),
            coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  return (select situacao from erp.mudancas_acesso where id = v_id);
end $$;

-- Liga ou desliga o centro num núcleo. Ligar vai pelo pedido (com o poder de fazer direto, ou o master, vale na hora);
-- desligar é direto, para quem tem o poder de ligar. Devolve 'aplicada', 'pendente' ou 'sem mudança'.
create or replace function api.ligar_centro(p_centro uuid, p_nucleo uuid, p_ligado boolean, p_motivo text default null) returns text
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
declare v_ligado boolean; v_id uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if not erp.tem_poder('ligar_centro', 'pedir') then
    raise exception 'Você não tem poder para ligar e desligar centro de custo em núcleo';
  end if;
  select ligado into v_ligado from erp.nucleo_centros where nucleo_economico_id = p_nucleo and centro_custo_id = p_centro;
  if not coalesce(p_ligado, false) then
    if not coalesce(v_ligado, false) then return 'sem mudança'; end if;
    update erp.nucleo_centros set ligado = false where nucleo_economico_id = p_nucleo and centro_custo_id = p_centro;
    return 'aplicada';
  end if;
  if v_ligado then return 'sem mudança'; end if;
  if v_motivo is null and not erp.tem_poder('ligar_centro', 'direto') then
    raise exception 'Diga o motivo do pedido para ligar o centro no núcleo';
  end if;
  v_id := erp.pedir_mudanca_acesso('nucleo_centros', case when v_ligado is null then 'incluir' else 'alterar' end,
                                   jsonb_build_object('nucleo_economico_id', p_nucleo, 'centro_custo_id', p_centro, 'ligado', true),
                                   coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  return (select situacao from erp.mudancas_acesso where id = v_id);
end $$;

-- O galho, pelo pedido (as conferências de nome e naturezas agora ficam no pedido, erp.pedir_mudanca_acesso).
create or replace function api.pedir_divisao(p_operacao text, p_dados jsonb, p_motivo text) returns jsonb language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if p_operacao not in ('incluir', 'alterar') then raise exception 'Divisão só se cria, renomeia, desativa ou reativa'; end if;
  v_id := erp.pedir_mudanca_acesso('divisoes', p_operacao, coalesce(p_dados, '{}'::jsonb),
                                   coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  return (select jsonb_build_object('pedido', m.id, 'situacao', m.situacao, 'divisao', m.dados->>'id')
            from erp.mudancas_acesso m where m.id = v_id);
end $$;

-- (valem para os pedidos de centro, de divisão e de ligar centro em núcleo)
create or replace function api.decidir_pedido_divisao(p_pedido uuid, p_aprova boolean, p_justificativa text) returns text language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
begin
  if not exists (select 1 from erp.mudancas_acesso where id = p_pedido and tabela in ('divisoes', 'nucleo_centros', 'centros_custo')) then
    raise exception 'Pedido não encontrado';
  end if;
  return erp.decidir_mudanca_acesso(p_pedido, p_aprova, nullif(trim(coalesce(p_justificativa, '')), ''));
end $$;

create or replace function api.cancelar_pedido_divisao(p_pedido uuid) returns void language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
begin
  if not exists (select 1 from erp.mudancas_acesso where id = p_pedido and tabela in ('divisoes', 'nucleo_centros', 'centros_custo')) then
    raise exception 'Pedido não encontrado';
  end if;
  perform erp.cancelar_mudanca_acesso(p_pedido);
end $$;

-- Só o usuário logado executa
do $$
declare f text;
begin
  foreach f in array array['api.poderes()', 'api.salvar_poder(uuid, text, boolean, boolean, boolean)',
                           'api.salvar_minimo_poder(text, integer)', 'api.centros_arvore()',
                           'api.criar_centro(text, uuid[], uuid[], text)', 'api.alterar_centro(uuid, text, boolean, text)',
                           'api.ligar_centro(uuid, uuid, boolean, text)', 'api.pedir_divisao(text, jsonb, text)',
                           'api.decidir_pedido_divisao(uuid, boolean, text)', 'api.cancelar_pedido_divisao(uuid)'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- conferência antes do commit
do $$ begin
  if exists (select 1 from pg_namespace n where n.nspname = 'erp'
              and (has_schema_privilege('erp_acesso', n.oid, 'create') or has_schema_privilege('erp_conferencia', n.oid, 'create')
                   or has_schema_privilege('erp_notificacoes', n.oid, 'create'))) then
    raise exception 'Conferência: create no esquema sobrou';
  end if;
  if (select count(*) from erp.regras_poder) <> 5 then raise exception 'Conferência: tipos de poder'; end if;
end $$;
revoke erp_conferencia, erp_acesso, erp_notificacoes from current_user;
do $$ begin
  if current_setting('bkm.tirar_erp_sistema', true) = 'sim' then execute format('revoke erp_sistema from %I', current_user); end if;
end $$;
commit;

-- Depois do commit (devem dar true; a última linha mostra quem ficou com cada poder)
select (select count(*) = 5 from erp.regras_poder) as tipos,
       (select relforcerowsecurity from pg_class where oid = 'erp.poderes_config'::regclass) as rls_forcado,
       has_function_privilege('authenticated', 'api.poderes()', 'EXECUTE') as tela_na_api,
       not has_function_privilege('anon', 'api.poderes()', 'EXECUTE') as anon_fora,
       not has_function_privilege('authenticated', 'erp._poder_de(uuid, text, text)', 'EXECUTE') as interna_fechada,
       (select pg_get_userbyid(proowner) = 'erp_acesso' from pg_proc where oid = 'erp.definir_poder(uuid, text, boolean, boolean, boolean)'::regprocedure) as dono_certo;
select u.nome, p.tipo, p.pedir, p.direto, p.aprovar from erp.poderes_config p join erp.usuarios u on u.id = p.user_id order by u.nome, p.tipo;

-- Para desfazer: não há volta simples (recria funções do pedido de acesso). Recriar o bkm_dev a partir das migrations sem esta.
