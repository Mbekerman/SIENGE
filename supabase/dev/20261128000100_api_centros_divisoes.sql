-- bkm_dev, 28/nov/2026: centros e divisões na tela, com a ligação de centro em núcleo por pedido aprovado (S-146)
-- (PR #151, migration 20261128000100). Colar inteiro no SQL Editor.
-- Se algo falhar, dá erro e nada fica. O corpo é o da migration; as quatro funções do pedido de acesso são recriadas
-- inteiras (definição final do PR) depois de conferir que a versão no banco é a esperada. O script só se dá os papéis
-- donos das funções (sem herdar, só set) durante a transação e os tira antes do commit.
begin;
grant erp_conferencia, erp_acesso to current_user with inherit false, set true;
-- erp_sistema: no bkm_dev o postgres já o tem (set true, inherit false, dado em 17/11). Só dá (e tira no fim) se ainda
-- não tiver; nunca mexe no grant que já existe.
do $$ begin
  if not exists (select 1 from pg_auth_members where roleid = 'erp_sistema'::regrole and member = current_user::regrole and set_option) then
    execute format('grant erp_sistema to %I with inherit false, set true', current_user);
    perform set_config('bkm.tirar_erp_sistema', 'sim', true);
  end if;
end $$;

-- Recria a função inteira como o dono dela, se a versão no banco for a esperada (sem comentários, espaços e quebras de
-- linha, que o editor do Supabase pode mudar). Não depende de achar trechos no texto dela.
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

-- Centros e divisões montados na tela (Moises, 28/11/2026: "essas árvores precisam ser editáveis/construíveis dentro do
-- sistema. Tem que poder incluir novas divisões, galhos e troncos"). O banco já tinha as regras: o centro de custo (o
-- tronco) é cadastro do administrador; a divisão (o galho, até 4 níveis abaixo do centro) só se cria, renomeia e desativa
-- por pedido aprovado (erp.pedir_mudanca_acesso, S-101); as naturezas liberadas ficam só no último nível (o de cima é a
-- soma) e mudam na hora pelo master, administrador, AF, AO ou AD; os modelos de naturezas são listas salvas.
-- Esta migration só abre esse caminho à tela, pelo esquema api (SECURITY INVOKER: valem o RLS e os gatilhos de sempre):
--   api.centros_arvore()            tudo o que a tela mostra, numa chamada
--   api.criar_centro / alterar_centro / ligar_centro   o tronco, suas naturezas e os núcleos em que vale
--   api.pedir_divisao / decidir_pedido_divisao / cancelar_pedido_divisao   o galho, pelo pedido
--   api.salvar_naturezas            a lista do último nível (liga e desliga na hora)
--   api.salvar_modelo_naturezas     guarda a lista marcada como modelo
-- E fecha uma falta: o centro de custo não tinha auditoria nem a trava de não se apagar.
-- S-146 (revisão de segurança; Moises, 28/11/2026, "Por pedido aprovado"): ligar um centro num núcleo libera lançamento,
-- então passa a ser pedido aprovado (erp.pedir_mudanca_acesso, tabela nucleo_centros), como a divisão: o master liga
-- na hora, os outros pedem e a lista de aprovadores de acesso aprova. Desligar continua direto (só fecha).
-- Mover galho de lugar continua recusado (tg_divisao): espera a decisão do Moises.

-- ---------------------------------------------------------------------------------------------
-- Centro de custo: não se apaga (desativa), nome sem espaços nas pontas, e auditoria
-- ---------------------------------------------------------------------------------------------
create function erp.tg_centro_custo() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE', 'TRUNCATE') then raise exception 'Centro de custo não se apaga; desative'; end if;
  new.nome := trim(new.nome);
  if length(new.nome) = 0 then raise exception 'Diga o nome do centro de custo'; end if;
  if length(new.nome) > 60 then raise exception 'O nome do centro de custo tem até 60 caracteres'; end if;
  return new;
end $$;
create trigger t_centro_custo before insert or update or delete on erp.centros_custo
  for each row execute function erp.tg_centro_custo();
create trigger t_centro_custo_truncate before truncate on erp.centros_custo
  for each statement execute function erp.tg_centro_custo();
select pg_temp.auditar('centros_custo', 'id');
revoke execute on function erp.tg_centro_custo() from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke execute on function erp.tg_centro_custo() from anon; end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- S-146: ligar centro num núcleo só pelo pedido aprovado
-- ---------------------------------------------------------------------------------------------

set local role erp_sistema;
insert into erp.regras_mudanca_acesso (tabela, rotulo) values ('nucleo_centros', 'Ligar centro de custo num núcleo (libera lançamento)');
reset role;

-- Ligar (incluir ligado ou passar de desligado a ligado) só pelo pedido aplicado (erp_acesso), pelo sistema ou pelo
-- master. Desligar e o resto continuam do administrador.
create or replace function erp.tg_nucleo_centros() returns trigger language plpgsql as $$
begin
  if tg_op in ('DELETE', 'TRUNCATE') then raise exception 'Não se apaga o vínculo; desligue o centro de custo no núcleo'; end if;
  if tg_op = 'UPDATE' and (new.nucleo_economico_id <> old.nucleo_economico_id or new.centro_custo_id <> old.centro_custo_id) then
    raise exception 'O vínculo não muda de núcleo nem de centro; desligue este e ligue outro';
  end if;
  if new.ligado and (tg_op = 'INSERT' or not old.ligado) then
    if erp.sistema() or erp.agindo_como('erp_acesso') or erp.sou_master() then return new; end if;
    raise exception 'Ligar centro de custo num núcleo libera lançamento: só por pedido aprovado (erp.pedir_mudanca_acesso)';
  end if;
  perform erp.exigir_admin();
  return new;
end $$;

-- a linha de hoje (para o "antes" e para saber se o pedido ficou velho)
select pg_temp.recriar('erp._linha_acesso(text, jsonb)'::regprocedure, '1ef2b501b5a70ba55a27f340bb70d32d', $def$CREATE OR REPLACE FUNCTION erp._linha_acesso(p_tabela text, d jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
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
    when 'aprovadores_acesso' then (select to_jsonb(t) from erp.aprovadores_acesso t where user_id = (d->>'user_id')::uuid)
    when 'regra_acesso' then (select to_jsonb(t) from erp.regra_acesso t)
    when 'naturezas' then (select jsonb_build_object('id', id, 'mae_id', mae_id, 'restrita', restrita) from erp.naturezas where id = (d->>'id')::uuid)
    when 'nucleos_economicos' then (select jsonb_build_object('id', id, 'tipo', tipo) from erp.nucleos_economicos where id = (d->>'id')::uuid)
    when 'usuarios' then (select jsonb_build_object('id', id, 'papel', papel, 'contador', contador, 'ativo', ativo, 'ativado_em', ativado_em) from erp.usuarios where id = (d->>'id')::uuid)
  end;
end $function$
$def$);

-- quem ganha com a ligação (não aprova): quem tem o centro num modelo atribuído ou numa exceção (de centro ou de
-- divisão dele), e os gestores e diretores da área do centro. Por centro, sem olhar o núcleo: a mais, nunca a menos.
select pg_temp.recriar('erp._beneficiarios_acesso(text, jsonb, jsonb)'::regprocedure, '90e921aece7928b5c432f9d9f4294165', $def$CREATE OR REPLACE FUNCTION erp._beneficiarios_acesso(p_tabela text, d jsonb, a jsonb)
 RETURNS uuid[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'erp', 'pg_catalog', 'pg_temp'
AS $function$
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
  elsif p_tabela = 'nucleo_centros' then
    return array(select a2.user_id from erp.atribuicoes a2 join erp.perfil_centros pc on pc.perfil_id = a2.perfil_id
                  where pc.centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid
                 union select user_id from erp.excecoes_centro
                        where centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid and nivel <> 'nenhum'
                 union select x.user_id from erp.excecoes_divisao x join erp.divisoes dv on dv.id = x.divisao_id
                        where dv.centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid and x.nivel <> 'nenhum'
                 union select user_id from erp.centro_aprovadores where centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid
                 union select user_id from erp.centro_diretores where centro_custo_id = coalesce(d->>'centro_custo_id', a->>'centro_custo_id')::uuid);
  elsif p_tabela = 'nucleos_economicos' then
    return array(select a2.user_id from erp.atribuicoes a2 join erp.atribuicao_tipos t on t.atribuicao_id = a2.id
                  where t.tipo_nucleo = d->>'tipo');
  end if;
  return '{}';
end $function$
$def$);

-- o pedido confere tudo, porque o administrador pode chamá-lo direto (não só pela tela)
select pg_temp.recriar('erp.pedir_mudanca_acesso(text, text, jsonb, text)'::regprocedure, '04012aedaa23a6f272e37e3c8c7e3d59', $def$CREATE OR REPLACE FUNCTION erp.pedir_mudanca_acesso(p_tabela text, p_operacao text, p_dados jsonb, p_motivo text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'erp', 'pg_catalog', 'pg_temp'
AS $function$
declare v_eu uuid := erp.eu(); v_antes jsonb; v_dados jsonb := p_dados; v_benef uuid[] := '{}'; v_min int;
        v_id uuid; v_aprov int; v_tipo text;
begin
  if v_eu is null then raise exception 'O pedido precisa de um usuário'; end if;
  -- dentro desta definer a marca erp_acesso vale; o administrador é conferido pelo cadastro
  if not coalesce((erp.meu_usuario()).administrador, false) and not erp.sou_master() then
    raise exception 'Só o administrador pode mudar a configuração';
  end if;
  if not exists (select 1 from erp.regras_mudanca_acesso where tabela = p_tabela)
     and p_tabela not in ('usuarios','centro_aprovadores','centro_diretores','listas_financeiro') then
    raise exception 'A tabela % não é de acesso', p_tabela;
  end if;
  if p_operacao not in ('incluir','alterar','excluir') then raise exception 'Operação inválida: %', p_operacao; end if;
  if p_tabela in ('naturezas','nucleos_economicos','regra_acesso','usuarios') and p_operacao <> 'alterar' then
    raise exception 'Em % o pedido só altera', p_tabela;
  end if;
  if p_tabela = 'divisoes' and p_operacao = 'excluir' then raise exception 'Divisão não se apaga; desative'; end if;
  if p_tabela = 'divisoes' and exists (select 1 from jsonb_object_keys(p_dados) k
                                        where k not in ('id','nome','ativa') and not (p_operacao = 'incluir' and k in ('centro_custo_id','mae_id','naturezas','copiar_de'))) then
    raise exception 'O pedido de divisão só cria (centro, nível de cima, nome e naturezas), renomeia e desativa';
  end if;
  -- as naturezas fazem parte da criação de cada nível (Moises, 15/11/2026): a lista marcada (à
  -- mão ou por modelo salvo) ou a cópia da lista de uma irmã; o primeiro nível abaixo de quem
  -- ainda tem lista pode copiar a dele (ele passa a ser a soma das de baixo)
  if p_tabela = 'divisoes' and p_operacao = 'incluir' then
    if p_dados ? 'copiar_de' then
      if p_dados ? 'naturezas' then
        raise exception 'Diga a lista de naturezas ou de quem copiar, não os dois';
      end if;
      perform erp._origem_naturezas(p_dados);
    elsif jsonb_typeof(p_dados->'naturezas') is distinct from 'array' or jsonb_array_length(p_dados->'naturezas') = 0 then
      raise exception 'Diga as naturezas liberadas para lançamento no nível novo (marcadas, por modelo ou copiadas de uma irmã)';
    end if;
  end if;
  if p_tabela = 'nucleo_centros' then
    if p_operacao = 'excluir' then raise exception 'O vínculo do centro com o núcleo não se apaga; desligue'; end if;
    if exists (select 1 from jsonb_object_keys(p_dados) k where k not in ('nucleo_economico_id','centro_custo_id','ligado')) then
      raise exception 'O pedido de centro no núcleo só leva o núcleo, o centro e ligado';
    end if;
    if (p_dados->>'ligado')::boolean is not true then
      raise exception 'O pedido só liga o centro no núcleo; desligar é direto';
    end if;
    if not exists (select 1 from erp.nucleos_economicos where id = (p_dados->>'nucleo_economico_id')::uuid and ativo) then
      raise exception 'Núcleo não encontrado (ou desativado)';
    end if;
    if not exists (select 1 from erp.centros_custo where id = (p_dados->>'centro_custo_id')::uuid and ativo) then
      raise exception 'Centro de custo não encontrado (ou desativado)';
    end if;
    if exists (select 1 from erp.nucleo_centros where nucleo_economico_id = (p_dados->>'nucleo_economico_id')::uuid
                and centro_custo_id = (p_dados->>'centro_custo_id')::uuid and ligado) then
      raise exception 'O centro já está ligado neste núcleo';
    end if;
    if exists (select 1 from erp.mudancas_acesso m where m.tabela = 'nucleo_centros' and m.situacao = 'pendente'
                and m.dados->>'nucleo_economico_id' = p_dados->>'nucleo_economico_id'
                and m.dados->>'centro_custo_id' = p_dados->>'centro_custo_id') then
      raise exception 'Já há um pedido pendente para ligar este centro neste núcleo';
    end if;
  end if;
  if p_tabela = 'usuarios' and exists (select 1 from jsonb_object_keys(p_dados) k where k not in ('id','papel','contador','ativo')) then
    raise exception 'O pedido de usuário só muda o papel e o contador e ativa o usuário novo (login, desativar e marca de sucessor: só o master)';
  end if;
  if p_tabela = 'usuarios' and p_dados ? 'ativo' and not (
       coalesce((p_dados->>'ativo')::boolean, false)
       and exists (select 1 from erp.usuarios where id = (p_dados->>'id')::uuid and not ativo and ativado_em is null)) then
    raise exception 'Pelo pedido, só se ativa o usuário novo (nunca ativado); desativar e reativar: só o master';
  end if;
  if p_tabela = 'usuarios' and exists (select 1 from erp.usuarios where id = (p_dados->>'id')::uuid and administrador)
     and (coalesce(p_dados->>'papel', 'leitura') not in ('analista','leitura') or coalesce((p_dados->>'contador')::boolean, false)) then
    raise exception 'Administrador não aprova nada no ERP: só papel analista ou leitura, sem contador';
  end if;
  if p_tabela = 'naturezas' and exists (select 1 from jsonb_object_keys(p_dados) k where k not in ('id','restrita','mae_id')) then
    raise exception 'O pedido de natureza só muda a marca restrita e o galho';
  end if;
  if p_tabela = 'nucleos_economicos' and exists (select 1 from jsonb_object_keys(p_dados) k where k not in ('id','tipo')) then
    raise exception 'O pedido de núcleo só muda o tipo';
  end if;
  -- chaves geradas no pedido, para o pedido de uma atribuição nova já poder levar núcleos e tipos
  if p_operacao = 'incluir' and p_tabela in ('perfis_modelo','atribuicoes','excecoes_natureza','divisoes') and not (v_dados ? 'id') then
    v_dados := v_dados || jsonb_build_object('id', gen_random_uuid());
  end if;
  v_antes := erp._linha_acesso(p_tabela, v_dados);
  if p_operacao = 'incluir' and v_antes is not null then raise exception 'Já existe: altere em vez de incluir'; end if;
  if p_operacao <> 'incluir' and v_antes is null then raise exception 'Não existe o registro a %', p_operacao; end if;
  if p_operacao = 'alterar' then v_dados := v_antes || v_dados; end if;

  v_benef := erp._beneficiarios_acesso(p_tabela, v_dados, v_antes);

  -- quem aprova
  if erp.sou_master() then
    v_tipo := 'nenhuma';                                     -- o master faz qualquer mudança na hora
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
  if v_tipo = 'nenhuma' then
    insert into erp.mudancas_acesso (tabela, operacao, dados, antes, beneficiarios, motivo, pedida_por, minimo, aprovacao)
    values (p_tabela, p_operacao, v_dados, v_antes, v_benef, p_motivo, v_eu, 0, v_tipo) returning id into v_id;
    perform erp._aplicar_mudanca_acesso(v_id);
    return v_id;
  end if;
  if v_tipo = 'master' then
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
  insert into erp.mudancas_acesso (tabela, operacao, dados, antes, beneficiarios, motivo, pedida_por, minimo, aprovacao)
  values (p_tabela, p_operacao, v_dados, v_antes, v_benef, p_motivo, v_eu, v_min, v_tipo) returning id into v_id;
  return v_id;
end $function$
$def$);

-- aplica: incluir com a linha já criada no meio do caminho fica obsoleto (em vez de travar o pedido no erro da chave)
select pg_temp.recriar('erp._aplicar_mudanca_acesso(uuid)'::regprocedure, 'ef7b19bc12682a365abb855214e87563', $def$CREATE OR REPLACE FUNCTION erp._aplicar_mudanca_acesso(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'erp', 'pg_catalog', 'pg_temp'
AS $function$
declare m erp.mudancas_acesso; d jsonb;
begin
  select * into m from erp.mudancas_acesso where id = p_id for update;
  d := m.dados;
  if m.operacao <> 'incluir' and erp._linha_acesso(m.tabela, d) is distinct from m.antes then
    update erp.mudancas_acesso set situacao = 'obsoleta', encerrada_em = clock_timestamp() where id = p_id;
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
        insert into erp.naturezas_liberadas (centro_custo_id, divisao_id, natureza_id)
        select distinct (select centro_custo_id from erp.divisoes where id = (d->>'id')::uuid), (d->>'id')::uuid, n::uuid
          from jsonb_array_elements_text(d->'naturezas') n
        on conflict do nothing;
      end if;
      -- o nível de cima (ou o centro) deixa de ter lista: vale a soma das de baixo
      delete from erp.naturezas_liberadas
       where centro_custo_id = (select centro_custo_id from erp.divisoes where id = (d->>'id')::uuid)
         and divisao_id is not distinct from (d->>'mae_id')::uuid;
    else update erp.divisoes set nome = d->>'nome', ativa = (d->>'ativa')::boolean where id = (d->>'id')::uuid; end if;
  when 'nucleo_centros' then
    if m.operacao = 'incluir' and erp._linha_acesso('nucleo_centros', d) is not null then
      update erp.mudancas_acesso set situacao = 'obsoleta', encerrada_em = clock_timestamp() where id = p_id;
      return;
    end if;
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
end $function$
$def$);

-- ---------------------------------------------------------------------------------------------
-- Leitura: a árvore inteira, com o que cada um pode fazer
-- ---------------------------------------------------------------------------------------------
create function api.centros_arvore() returns jsonb language sql stable security invoker
set search_path = pg_catalog, pg_temp as $$
  select case when erp.membro() then jsonb_build_object(
    'pode', jsonb_build_object(
      'centro', erp.sou_admin(),                                   -- cria, renomeia e desativa o tronco; liga num núcleo pelo pedido
      'divisao', erp.sou_admin(),                                  -- pede (o master faz na hora)
      'naturezas', erp.sou_admin() or erp.financeiro(),            -- liga e desliga na hora, e salva modelo
      'na_hora', erp.sou_master()),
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
    -- os pedidos de divisão e de ligar centro em núcleo ainda pendentes que a pessoa vê (o RLS de mudancas_acesso: quem gere acesso e quem pediu)
    'pedidos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'tabela', m.tabela, 'operacao', m.operacao, 'dados', m.dados, 'antes', m.antes, 'motivo', m.motivo,
        'pedida_por', (select u.nome from erp.usuarios u where u.id = m.pedida_por), 'meu', m.pedida_por = erp.eu(),
        'pedida_em', m.pedida_em, 'minimo', m.minimo,
        'votos', (select count(*) from erp.mudanca_acesso_votos v where v.mudanca_id = m.id and v.aprova),
        'posso_decidir', m.pedida_por is distinct from erp.eu()
            and not exists (select 1 from erp.mudanca_acesso_votos v where v.mudanca_id = m.id and v.user_id = erp.eu())
            and (erp.sou_master()
                 or (m.aprovacao in ('lista', 'unanime') and exists (select 1 from erp.aprovadores_acesso a where a.user_id = erp.eu()))
                 or (m.aprovacao = 'delegado' and exists (select 1 from erp.delegados_acesso a where a.user_id = erp.eu()))))
        order by m.pedida_em)
        from erp.mudancas_acesso m where m.tabela in ('divisoes', 'nucleo_centros') and m.situacao = 'pendente'), '[]'::jsonb),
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

-- ---------------------------------------------------------------------------------------------
-- Naturezas marcadas: só naturezas de último nível e ativas, sem repetição
-- ---------------------------------------------------------------------------------------------
create function api._naturezas_validas(p_naturezas uuid[]) returns uuid[] language plpgsql stable security invoker
set search_path = pg_catalog, pg_temp as $$
declare v uuid[];
begin
  select coalesce(array_agg(distinct x), '{}') into v from unnest(coalesce(p_naturezas, '{}')) x where x is not null;
  if exists (select 1 from unnest(v) x where not exists (select 1 from erp.naturezas n where n.id = x)) then
    raise exception 'Natureza não encontrada';
  end if;
  if exists (select 1 from unnest(v) x join erp.naturezas n on n.id = x where not n.ativa or not erp.natureza_folha(n.id)) then
    raise exception 'Só se liberam naturezas ativas do último nível';
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Tronco: o centro de custo
-- ---------------------------------------------------------------------------------------------
-- Cria o centro com a lista de naturezas (sem ela não se lança nada nele) e pede a ligação nos núcleos em que vale (um
-- pedido por núcleo; do master vale na hora, dos outros espera a aprovação, S-146).
create function api.criar_centro(p_nome text, p_naturezas uuid[], p_nucleos uuid[], p_motivo text default null) returns uuid
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_nat uuid[]; v_n uuid;
begin
  if not erp.sou_admin() then raise exception 'Só o administrador cria centro de custo'; end if;
  if exists (select 1 from erp.centros_custo where lower(nome) = lower(trim(coalesce(p_nome, '')))) then
    raise exception 'Já existe um centro de custo com este nome';
  end if;
  v_nat := api._naturezas_validas(p_naturezas);
  if cardinality(v_nat) = 0 then raise exception 'Marque as naturezas liberadas para lançamento no centro novo'; end if;
  insert into erp.centros_custo (nome) values (p_nome) returning id into v_id;
  insert into erp.naturezas_liberadas (centro_custo_id, natureza_id) select v_id, x from unnest(v_nat) x on conflict do nothing;
  for v_n in select distinct x from unnest(coalesce(p_nucleos, '{}')) x where x is not null loop
    perform api.ligar_centro(v_id, v_n, true, p_motivo);
  end loop;
  return v_id;
end $$;

-- Renomeia, desativa ou reativa o centro (nulo = não muda).
create function api.alterar_centro(p_centro uuid, p_nome text, p_ativo boolean) returns void language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
begin
  if not erp.sou_admin() then raise exception 'Só o administrador muda centro de custo'; end if;
  if p_nome is not null and exists (select 1 from erp.centros_custo where lower(nome) = lower(trim(p_nome)) and id <> p_centro) then
    raise exception 'Já existe um centro de custo com este nome';
  end if;
  update erp.centros_custo set nome = coalesce(p_nome, nome), ativo = coalesce(p_ativo, ativo) where id = p_centro;
  if not found then raise exception 'Centro de custo não encontrado'; end if;
end $$;

-- Liga ou desliga o centro num núcleo. Ligar libera lançamento: vai pelo pedido (do master vale na hora; dos outros
-- espera a aprovação, S-146). Desligar é direto: não apaga o histórico, só impede lançamento novo.
-- Devolve 'aplicada', 'pendente' ou 'sem mudança'.
create function api.ligar_centro(p_centro uuid, p_nucleo uuid, p_ligado boolean, p_motivo text default null) returns text
language plpgsql security invoker set search_path = pg_catalog, pg_temp as $$
declare v_ligado boolean; v_id uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if not erp.sou_admin() then raise exception 'Só o administrador liga e desliga centro de custo no núcleo'; end if;
  select ligado into v_ligado from erp.nucleo_centros where nucleo_economico_id = p_nucleo and centro_custo_id = p_centro;
  if not coalesce(p_ligado, false) then
    if not coalesce(v_ligado, false) then return 'sem mudança'; end if;
    update erp.nucleo_centros set ligado = false where nucleo_economico_id = p_nucleo and centro_custo_id = p_centro;
    return 'aplicada';
  end if;
  if v_ligado then return 'sem mudança'; end if;
  if v_motivo is null and not erp.sou_master() then raise exception 'Diga o motivo do pedido para ligar o centro no núcleo'; end if;
  v_id := erp.pedir_mudanca_acesso('nucleo_centros', case when v_ligado is null then 'incluir' else 'alterar' end,
                                   jsonb_build_object('nucleo_economico_id', p_nucleo, 'centro_custo_id', p_centro, 'ligado', true),
                                   coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  return (select situacao from erp.mudancas_acesso where id = v_id);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Galho: a divisão, sempre pelo pedido (o master faz na hora; os outros esperam a aprovação)
-- ---------------------------------------------------------------------------------------------
-- p_operacao 'incluir' (centro_custo_id ou mae_id, nome, e naturezas ou copiar_de) ou 'alterar' (id, e nome ou ativa).
-- Devolve o pedido, a situação dele (aplicada ou pendente) e a divisão.
create function api.pedir_divisao(p_operacao text, p_dados jsonb, p_motivo text) returns jsonb language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
declare v_dados jsonb := coalesce(p_dados, '{}'::jsonb); v_id uuid; v_motivo text := nullif(trim(coalesce(p_motivo, '')), '');
begin
  if p_operacao not in ('incluir', 'alterar') then raise exception 'Divisão só se cria, renomeia, desativa ou reativa'; end if;
  if v_dados ? 'nome' then
    v_dados := jsonb_set(v_dados, '{nome}', to_jsonb(trim(v_dados->>'nome')));
    if length(v_dados->>'nome') = 0 then raise exception 'Diga o nome da divisão'; end if;
    if length(v_dados->>'nome') > 60 then raise exception 'O nome da divisão tem até 60 caracteres'; end if;
  end if;
  if p_operacao = 'incluir' then
    if not v_dados ? 'nome' then raise exception 'Diga o nome da divisão'; end if;
    if v_dados ? 'naturezas' then
      v_dados := jsonb_set(v_dados, '{naturezas}',
                           to_jsonb(api._naturezas_validas(array(select jsonb_array_elements_text(v_dados->'naturezas')::uuid))));
    end if;
    -- o mesmo nome no mesmo nível de cima já existe ou já foi pedido
    if exists (select 1 from erp.divisoes d
                where d.centro_custo_id = coalesce((select x.centro_custo_id from erp.divisoes x where x.id = (v_dados->>'mae_id')::uuid),
                                                   (v_dados->>'centro_custo_id')::uuid)
                  and d.mae_id is not distinct from (v_dados->>'mae_id')::uuid and lower(d.nome) = lower(v_dados->>'nome'))
       or exists (select 1 from erp.mudancas_acesso m where m.tabela = 'divisoes' and m.situacao = 'pendente' and m.operacao = 'incluir'
                     and m.dados->>'mae_id' is not distinct from v_dados->>'mae_id'
                     and (v_dados ? 'mae_id' or m.dados->>'centro_custo_id' = v_dados->>'centro_custo_id')
                     and lower(m.dados->>'nome') = lower(v_dados->>'nome')) then
      raise exception 'Já existe (ou já foi pedida) uma divisão com este nome no mesmo lugar';
    end if;
  end if;
  v_id := erp.pedir_mudanca_acesso('divisoes', p_operacao, v_dados,
                                   coalesce(v_motivo, case when erp.sou_master() then 'Pela tela Centros e divisões' end));
  return (select jsonb_build_object('pedido', m.id, 'situacao', m.situacao, 'divisao', m.dados->>'id')
            from erp.mudancas_acesso m where m.id = v_id);
end $$;

-- (os dois valem também para o pedido de ligar centro em núcleo)
create function api.decidir_pedido_divisao(p_pedido uuid, p_aprova boolean, p_justificativa text) returns text language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
begin
  if not exists (select 1 from erp.mudancas_acesso where id = p_pedido and tabela in ('divisoes', 'nucleo_centros')) then
    raise exception 'Pedido de divisão não encontrado';
  end if;
  return erp.decidir_mudanca_acesso(p_pedido, p_aprova, nullif(trim(coalesce(p_justificativa, '')), ''));
end $$;

create function api.cancelar_pedido_divisao(p_pedido uuid) returns void language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
begin
  if not exists (select 1 from erp.mudancas_acesso where id = p_pedido and tabela in ('divisoes', 'nucleo_centros')) then
    raise exception 'Pedido de divisão não encontrado';
  end if;
  perform erp.cancelar_mudanca_acesso(p_pedido);
end $$;

-- ---------------------------------------------------------------------------------------------
-- Naturezas do último nível (ou do centro sem divisão): a lista inteira, como fica
-- ---------------------------------------------------------------------------------------------
-- Desliga as que saíram e liga as que entraram; as travas de sempre valem (nível com níveis abaixo é a soma; natureza
-- com contrato ativo não se desliga). Devolve quantas mudaram.
create function api.salvar_naturezas(p_centro uuid, p_divisao uuid, p_naturezas uuid[]) returns int language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
declare v_nat uuid[]; n_sai int; n_entra int;
begin
  if not (erp.sou_admin() or erp.financeiro()) then
    raise exception 'Só o master, o administrador e AF, AO ou AD ligam e desligam naturezas';
  end if;
  if p_divisao is not null and not exists (select 1 from erp.divisoes where id = p_divisao and centro_custo_id = p_centro) then
    raise exception 'A divisão não é deste centro de custo';
  end if;
  if p_divisao is null and not exists (select 1 from erp.centros_custo where id = p_centro) then
    raise exception 'Centro de custo não encontrado';
  end if;
  if (p_divisao is null and exists (select 1 from erp.divisoes where centro_custo_id = p_centro and ativa))
     or (p_divisao is not null and not erp.divisao_folha(p_divisao)) then
    raise exception 'Este nível tem níveis abaixo: as naturezas dele são a soma das de baixo';
  end if;
  v_nat := api._naturezas_validas(p_naturezas);
  -- só confere ativa e último nível das que entram; as que já estavam (e uma natureza que virou galho) só podem sair
  delete from erp.naturezas_liberadas l
   where l.centro_custo_id = p_centro and l.divisao_id is not distinct from p_divisao and not (l.natureza_id = any (v_nat));
  get diagnostics n_sai = row_count;
  insert into erp.naturezas_liberadas (centro_custo_id, divisao_id, natureza_id)
  select p_centro, p_divisao, x from unnest(v_nat) x on conflict do nothing;
  get diagnostics n_entra = row_count;
  return n_sai + n_entra;
end $$;

-- Guarda a lista marcada como modelo, para aplicar em outro nível depois.
create function api.salvar_modelo_naturezas(p_nome text, p_naturezas uuid[]) returns uuid language plpgsql
security invoker set search_path = pg_catalog, pg_temp as $$
declare v_id uuid; v_nat uuid[] := api._naturezas_validas(p_naturezas); v_nome text := trim(coalesce(p_nome, ''));
begin
  if not (erp.sou_admin() or erp.financeiro()) then
    raise exception 'Só o master, o administrador e AF, AO ou AD salvam modelos de naturezas';
  end if;
  if length(v_nome) = 0 then raise exception 'Diga o nome do modelo'; end if;
  if length(v_nome) > 60 then raise exception 'O nome do modelo tem até 60 caracteres'; end if;
  if cardinality(v_nat) = 0 then raise exception 'O modelo precisa de pelo menos uma natureza'; end if;
  if exists (select 1 from erp.modelos_naturezas where lower(nome) = lower(v_nome)) then
    raise exception 'Já existe um modelo com este nome';
  end if;
  insert into erp.modelos_naturezas (nome) values (v_nome) returning id into v_id;
  insert into erp.modelo_naturezas (modelo_id, natureza_id) select v_id, x from unnest(v_nat) x;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Segurança: só o usuário logado executa
-- ---------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['api.centros_arvore()', 'api._naturezas_validas(uuid[])', 'api.criar_centro(text, uuid[], uuid[], text)',
                           'api.alterar_centro(uuid, text, boolean)', 'api.ligar_centro(uuid, uuid, boolean, text)',
                           'api.pedir_divisao(text, jsonb, text)', 'api.decidir_pedido_divisao(uuid, boolean, text)',
                           'api.cancelar_pedido_divisao(uuid)', 'api.salvar_naturezas(uuid, uuid, uuid[])',
                           'api.salvar_modelo_naturezas(text, uuid[])'] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

-- conferência antes do commit
do $$ begin
  if exists (select 1 from pg_namespace n where n.nspname = 'erp'
              and (has_schema_privilege('erp_acesso', n.oid, 'create') or has_schema_privilege('erp_conferencia', n.oid, 'create'))) then
    raise exception 'Conferência: create no esquema sobrou';
  end if;
  if not exists (select 1 from erp.regras_mudanca_acesso where tabela = 'nucleo_centros') then raise exception 'Conferência: regra'; end if;
end $$;
revoke erp_conferencia, erp_acesso from current_user;
do $$ begin
  if current_setting('bkm.tirar_erp_sistema', true) = 'sim' then execute format('revoke erp_sistema from %I', current_user); end if;
end $$;
commit;

-- Depois do commit (devem dar true)
select (select count(*) = 1 from pg_trigger where tgrelid = 'erp.centros_custo'::regclass and tgname = 't_aud_centros_custo') as auditoria_centro,
       has_function_privilege('authenticated', 'api.ligar_centro(uuid, uuid, boolean, text)', 'EXECUTE') as tela_na_api,
       not has_function_privilege('anon', 'api.ligar_centro(uuid, uuid, boolean, text)', 'EXECUTE') as anon_fora,
       (select prosecdef from pg_proc where oid = 'erp._aplicar_mudanca_acesso(uuid)'::regprocedure) as aplicar_definer;

-- Para desfazer: não há volta simples (recria funções do pedido de acesso). Recriar o bkm_dev a partir das migrations sem esta.
