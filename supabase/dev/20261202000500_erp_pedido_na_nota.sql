-- bkm_dev, 2/dez/2026: pedido de compra, parte 5, a nota casa com o pedido pelo número (migration 20261202000500).
-- Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration (a função recriada confere
-- antes que a versão no banco é a esperada). Não precisa de papel nenhum: a função é do postgres.
begin;

-- Pedido de compra, parte 5: a nota casa com o pedido pelo número (plano aprovado pelo Moises em 2/12/2026, "Ok").
--
-- O leitor tira da nota o número do pedido (xPed da NF-e, ou "Pedido 123" / "Pedido BKM nº 123" no texto da NFS-e e
-- das informações complementares) e manda em api.identificar_nota no campo "pedido". A identificação passa a trazer o
-- pedido de compra aprovado como candidato próprio (tipo 'pedido'):
--   - pelo número escrito na nota: 10 pontos a mais, com o motivo "número do pedido na nota", no alto da lista;
--   - pelo fornecedor, como os contratos, quando o pedido aprovado tem saldo.
-- O pedido de outro fornecedor nunca entra, nem com o número na nota (a nota pode citar o pedido errado); com o CNPJ
-- do emitente lido e sem cadastro, nenhum pedido entra (S-156); sem CNPJ lido, o número sugere ("fornecedor não lido"). Pedido em
-- aprovação, recusado, encerrado ou cancelado não entra. O pedido aparece uma vez só: as previsões do pedido (origem
-- 'pedido') e o pedido como contrato saem da lista, porque escolher o pedido já traz as previsões dele na tela.
-- O saldo é o do pedido (valor menos o lançado, pela erp.pedido_lancado da parte 4); a data é a da previsão aberta do
-- pedido mais perto do vencimento lido. Roda com o login e o RLS de quem chama, como antes.
-- Portabilidade: SQL e plpgsql padrão.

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

select pg_temp.recriar('api.identificar_nota(jsonb)'::regprocedure, 'b7201a97782ace8ad658a3c8eeac6db0',
$def$create or replace function api.identificar_nota(p jsonb) returns jsonb language plpgsql stable security invoker
set search_path = pg_catalog, pg_temp as $$
declare
  v_tom text := nullif(upper(regexp_replace(coalesce(p->>'tomador', ''), '[^0-9A-Za-z]', '', 'g')), '');
  v_emi text := nullif(upper(regexp_replace(coalesce(p->>'emitente', ''), '[^0-9A-Za-z]', '', 'g')), '');
  v_valor numeric := nullif(p->>'valor', '')::numeric;
  v_venc date := nullif(p->>'vencimento', '')::date;
  v_emissao date := nullif(p->>'emissao', '')::date;
  v_ref date;
  -- o número do pedido de compra escrito na nota (xPed da NF-e ou "Pedido 123" no texto), só os dígitos
  v_ped text := nullif(ltrim(regexp_replace(coalesce(p->>'pedido', ''), '[^0-9]', '', 'g'), '0'), '');
  v_emp uuid; v_forn uuid;
  r jsonb := '{}'::jsonb;
begin
  if not erp.escrevo() then return null; end if;
  v_ref := coalesce(v_venc, v_emissao);

  select e.id into v_emp from erp.empresas e join erp.pessoas pe on pe.id = e.pessoa_id where pe.documento = v_tom and e.ativa;
  select pe.id into v_forn from erp.pessoas pe where pe.documento = v_emi and pe.ativa;

  r := r || jsonb_build_object(
    'empresa', (select jsonb_build_object('id', e.id, 'nome', coalesce(e.apelido, pe.nome), 'razao_social', pe.nome, 'documento', pe.documento)
                  from erp.empresas e join erp.pessoas pe on pe.id = e.pessoa_id where e.id = v_emp),
    'fornecedor', (select jsonb_build_object('id', pe.id, 'nome', pe.nome, 'documento', pe.documento,
                            'fornecedor', exists (select 1 from erp.pessoa_papeis pp where pp.pessoa_id = pe.id and pp.papel = 'fornecedor'))
                     from erp.pessoas pe where pe.id = v_forn),
    'nota_repetida', coalesce((select jsonb_agg(jsonb_build_object('documento_id', d.id, 'tipo', d.tipo, 'numero', d.numero,
                                 'serie', nullif(d.serie, ''), 'emissao', d.emissao, 'valor', d.valor_bruto, 'situacao', d.situacao,
                                 'titulo_id', (select t.id from erp.titulos t where t.documento_id = d.id and t.tipo = 'fornecedor'
                                                 and t.situacao <> 'cancelado' order by t.criado_em desc limit 1)))
                                 from erp.documentos_fiscais d
                                where v_forn is not null and d.emitente_id = v_forn and d.situacao <> 'cancelado'
                                  and (erp.numero_documento_chave(d.numero) = erp.numero_documento_chave(p->>'numero') or (erp.numero_documento_chave(p->>'numero') is null and erp.numero_documento_chave(d.numero) is null and v_valor is not null and v_emissao is not null and d.valor_bruto = v_valor and d.emissao = v_emissao))
                                  and (coalesce(p->>'tipo', '') = '' or d.tipo = p->>'tipo')), '[]'::jsonb));

  -- candidatos: previsões abertas, contratos ativos e pedidos de compra aprovados da empresa (ou de qualquer empresa, se
  -- ela não foi achada). O pedido aparece uma vez só, como pedido (as previsões e o contrato dele saem da lista)
  r := r || jsonb_build_object('candidatos', coalesce((select jsonb_agg(c.j order by c.pontos desc, c.prev desc, c.data nulls last) from (
    select x.pontos, x.data, x.tipo = 'previsao' as prev, jsonb_build_object('tipo', x.tipo, 'id', x.id, 'compromisso_id', x.compromisso_id,
             'compromisso_tipo', x.compromisso_tipo, 'numero', x.numero, 'descricao', x.descricao, 'valor', x.valor,
             'data', x.data, 'empresa_id', x.empresa_id, 'pontos', x.pontos, 'motivos', x.motivos, 'rateio', x.rateio) as j
      from (
        -- previsão aberta com saldo
        select 'previsao' as tipo, v.id, v.compromisso_id, (select c.tipo from erp.compromissos c where c.id = v.compromisso_id) as compromisso_tipo,
               (select c.numero from erp.compromissos c where c.id = v.compromisso_id) as numero,
               coalesce(v.descricao, (select vn.caminho from erp.v_naturezas vn where vn.id = v.natureza_id)) as descricao,
               v.saldo as valor, v.data_prevista as data, v.empresa_id,
               erp.pontos_candidato(v.pessoa_id = v_forn, v.pessoa_id is null, v.saldo, v_valor, v.data_prevista, v_ref) as pontos,
               to_jsonb(array_remove(array[
                 case when v.pessoa_id = v_forn then 'mesmo fornecedor' when v.pessoa_id is null then 'previsão sem fornecedor' end,
                 case when v_valor > 0 and abs(v.saldo - v_valor) <= v_valor * 0.01 then 'mesmo valor'
                      when v_valor > 0 and abs(v.saldo - v_valor) <= v_valor * 0.10 then 'valor próximo' end,
                 case when v_ref is not null and abs(v.data_prevista - v_ref) <= 15 then 'data próxima' end], null)) as motivos,
               jsonb_build_array(jsonb_build_object('nucleo', v.nucleo_economico_id, 'centro', v.centro_custo_id,
                                   'divisao', coalesce(v.subdivisao_id, v.divisao_id), 'natureza', v.natureza_id, 'percentual', 100)) as rateio
          from erp.v_previsoes v
         where v.situacao = 'aberta' and v.sentido = 'pagar' and v.saldo > 0
           and (v_emp is null or v.empresa_id = v_emp)
           and (v.pessoa_id is null or v.pessoa_id = v_forn)
           and v.origem is distinct from 'pedido'
        union all
        -- contrato ativo do fornecedor
        select 'contrato', c.id, c.id, c.tipo, c.numero, c.descricao, x.valor, x.data, c.empresa_id,
               erp.pontos_candidato(true, false, x.valor, v_valor, x.data, v_ref),
               to_jsonb(array_remove(array['mesmo fornecedor',
                 case when v_valor > 0 and abs(x.valor - v_valor) <= v_valor * 0.01 then 'mesmo valor'
                      when v_valor > 0 and abs(x.valor - v_valor) <= v_valor * 0.10 then 'valor próximo' end,
                 case when v_ref is not null and x.data is not null and abs(x.data - v_ref) <= 15 then 'vencimento do contrato' end], null)),
               coalesce((select jsonb_agg(jsonb_build_object('nucleo', cr.nucleo_economico_id, 'centro', cr.centro_custo_id,
                                  'divisao', coalesce(cr.subdivisao_id, cr.divisao_id), 'natureza', cr.natureza_id,
                                  'percentual', cr.percentual) order by cr.percentual desc)
                           from erp.compromisso_rateios cr where cr.compromisso_id = c.id), '[]'::jsonb)
          from erp.compromissos c
          cross join lateral (select case when c.tipo in ('assinatura', 'consumo') then coalesce(c.valor_periodo, c.faixa_mensal)
                                          else c.valor_total - coalesce((select sum(t.valor) from erp.titulos t
                                                                          where t.compromisso_id = c.id and t.situacao <> 'cancelado'), 0) end as valor,
                                     case when c.dia_vencimento is not null and v_ref is not null
                                          then least(date_trunc('month', v_ref)::date + (c.dia_vencimento - 1),
                                                     (date_trunc('month', v_ref) + interval '1 month - 1 day')::date) end as data) x
         where v_forn is not null and c.pessoa_id = v_forn and c.situacao = 'ativo' and c.tipo <> 'pedido'
           and (v_emp is null or c.empresa_id = v_emp)
           and (c.fim is null or v_ref is null or c.fim >= v_ref - 60)
        union all
        -- pedido de compra aprovado: pelo fornecedor (com saldo) ou pelo número escrito na nota, que vale 10 pontos a
        -- mais e põe o pedido no alto da lista. Pedido de outro fornecedor nunca entra, nem com o número na nota.
        select 'pedido', c.id, c.id, c.tipo, c.numero, c.descricao, x.saldo, x.data, c.empresa_id,
               erp.pontos_candidato(c.pessoa_id = v_forn, false, x.saldo, v_valor, x.data, v_ref)
                 + case when c.numero = v_ped then 10 else 0 end,
               to_jsonb(array_remove(array[
                 case when c.numero = v_ped then 'número do pedido na nota' end,
                 case when c.pessoa_id = v_forn then 'mesmo fornecedor' when v_emi is null then 'fornecedor não lido' end,
                 case when v_valor > 0 and abs(x.saldo - v_valor) <= v_valor * 0.01 then 'mesmo valor'
                      when v_valor > 0 and abs(x.saldo - v_valor) <= v_valor * 0.10 then 'valor próximo' end,
                 case when v_ref is not null and x.data is not null and abs(x.data - v_ref) <= 15 then 'parcela do pedido próxima' end,
                 case when x.saldo <= 0 then 'pedido sem saldo' end], null)),
               coalesce((select jsonb_agg(jsonb_build_object('nucleo', cr.nucleo_economico_id, 'centro', cr.centro_custo_id,
                                  'divisao', coalesce(cr.subdivisao_id, cr.divisao_id), 'natureza', cr.natureza_id,
                                  'percentual', cr.percentual) order by cr.percentual desc)
                           from erp.compromisso_rateios cr where cr.compromisso_id = c.id), '[]'::jsonb)
          from erp.compromissos c
          cross join lateral (select c.valor_total - coalesce(erp.pedido_lancado(c.id), 0) as saldo,
                                     (select q.data_prevista from erp.previsoes q
                                       where q.compromisso_id = c.id and q.situacao = 'aberta'
                                       order by abs(q.data_prevista - coalesce(v_ref, current_date)), q.data_prevista limit 1) as data) x
         where c.tipo = 'pedido' and c.situacao = 'ativo'
           and exists (select 1 from erp.pedido_aprovados pa where pa.compromisso_id = c.id and pa.versao = c.aprovacao_versao)
           and (c.numero = v_ped or (v_forn is not null and c.pessoa_id = v_forn and x.saldo > 0))
           -- o fornecedor do pedido tem de ser o da nota; com o emitente lido e sem cadastro, nenhum pedido entra
           -- (S-156); só sem emitente lido o número sugere, com o motivo "fornecedor não lido"
           and (c.pessoa_id = v_forn or (v_emi is null and c.numero = v_ped))
           and (v_emp is null or c.empresa_id = v_emp)
      ) x where x.pontos >= 4
     order by x.pontos desc, x.tipo = 'previsao' desc, x.data nulls last limit 10) c), '[]'::jsonb));

  -- a última forma de pagamento usada com o fornecedor, num título que a pessoa vê (a chave PIX se repete; a linha
  -- do boleto, não: do boleto volta só a forma)
  r := r || jsonb_build_object('pagamento', (
    select jsonb_build_object('forma', g.forma, 'pix_tipo', g.pix_tipo, 'pix_chave', g.pix_chave, 'de_titulo', t.id)
      from erp.parcela_pagamentos g join erp.titulos t on t.id = g.titulo_id
     where v_forn is not null and t.pessoa_id = v_forn and t.sentido = 'pagar' and t.situacao <> 'cancelado'
     order by t.criado_em desc, g.numero desc limit 1));
  return r;
end $$$def$);

-- continua só do usuário logado
revoke execute on function api.identificar_nota(jsonb) from public;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then revoke execute on function api.identificar_nota(jsonb) from anon; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then revoke execute on function api.identificar_nota(jsonb) from service_role; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then grant execute on function api.identificar_nota(jsonb) to authenticated; end if;
end $$;
commit;

-- Depois do commit (todas devem dar true)
select has_function_privilege('authenticated', 'api.identificar_nota(jsonb)', 'EXECUTE') as logado,
       not has_function_privilege('anon', 'api.identificar_nota(jsonb)', 'EXECUTE') as fora_do_anonimo,
       pg_get_functiondef('api.identificar_nota(jsonb)'::regprocedure) like '%número do pedido na nota%' as com_pedido;

-- Para desfazer: recriar api.identificar_nota com a versão de antes (a da migration 20261124001000, sem o candidato
-- 'pedido' e sem tirar as previsões do pedido e o pedido como contrato da lista).
