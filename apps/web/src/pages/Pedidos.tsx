// Pedidos de compra (Moises, 2/12/2026; plano aprovado, parte 4): a lista agrupada pelo estado, com os contadores que
// filtram, e a gaveta do pedido com itens, parcelas, quem aprova, as notas lançadas e o saldo. Mesmo desenho de Contas
// recorrentes (Contratos.tsx); lê api.pedidos e api.pedido (migration 20261202000400).
import { useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Link, useNavigate, useSearchParams } from 'react-router-dom';
import { Alerta, COR, Cab, Carregando, Chip, Colunas, Gaveta, Grupo, Ic, Kv, Li, Secao, Tiles, Vazio, type Cor, type CorChip, type Linha } from '../components/Comum';
import { useDecisao } from '../components/Decisao';
import { data, dataCurta, dataHora, reais } from '../lib/format';
import { acha, usePagina } from '../lib/navegar';
import { mensagemErro, rpc } from '../lib/supabase';
import { useSessao } from '../lib/sessao';
import type { EstadoPedido, Pedido, PedidoDetalhe } from '../lib/tipos';
import { pagDoBanco, pagaOutro, textoPag } from './ComoPaga';
import { NovoPedido } from './NovoPedido';
import { AnexosDoPedido } from './PedidoAnexos';
import { ETAPA } from './Titulos';

type F = 'aprovacao' | 'aprovado' | 'recusado' | 'fim';
export const ESTADO: Record<EstadoPedido, [string, CorChip]> = {
  aprovacao: ['Em aprovação', 'az'], aprovado: ['Aprovado', 'ok'], recusado: ['Recusado', 'cr'], encerrado: ['Encerrado', 'ci'], cancelado: ['Cancelado', 'ci'],
};
const G: [F, string, Cor, EstadoPedido[]][] = [
  ['aprovacao', 'Em aprovação', COR.azul, ['aprovacao']],
  ['recusado', 'Recusados', COR.vermelho, ['recusado']],
  ['aprovado', 'Aprovados', COR.verde, ['aprovado']],
  ['fim', 'Encerrados e cancelados', COR.cinza, ['encerrado', 'cancelado']],
];
const COLS = [24, 12, 17, 15, 10, 11, 11];
const ROT = [{ t: 'Fornecedor' }, { t: 'Pedido' }, { t: 'Descrição', x: true }, { t: 'Área', x: true }, { t: 'Próx. parcela' }, { t: 'Saldo', r: true }, { t: 'Valor', r: true }];
const soma = (l: Pedido[]) => l.reduce((a, p) => a + Number(p.valor), 0);

export function Pedidos() {
  const pg = usePagina<F>('/pedidos');
  const q = useQuery({ queryKey: ['pedidos'], queryFn: () => rpc<Pedido[]>('pedidos') });
  const { eu } = useSessao();
  const [sp, setSp] = useSearchParams();
  const nav = useNavigate();
  const janela = sp.get('novo') === '1' ? 'novo' : sp.get('alterar') === '1' ? 'alterar' : null;
  const semJanela = () => { const n = new URLSearchParams(sp); n.delete('novo'); n.delete('alterar'); const s = n.toString(); return s ? `?${s}` : ''; };
  const abrir = (k: 'novo' | 'alterar' | null) => { const n = new URLSearchParams(sp); n.delete('novo'); n.delete('alterar'); if (k) n.set(k, '1'); setSp(n); };
  const todos = (q.data ?? []).filter(p => acha(pg.busca, p.fornecedor, p.numero, `pedido ${p.numero}`, p.descricao, p.areas, p.naturezas, p.empresa));
  const grupos = G.filter(g => (pg.filtro ? pg.filtro === g[0] : g[0] !== 'fim'));
  const linha = (p: Pedido): Linha => {
    const chip = p.estado === 'aprovacao' && p.aprovado_antes ? <Chip t="Alterado" c="at" /> : null;
    return {
      id: p.id,
      titulo: p.fornecedor ?? p.descricao,
      cels: [
        { c: <span className="selo-l"><span className="num">{p.numero}</span>{chip}</span> },
        { c: p.descricao, x: true },
        { c: p.areas, x: true },
        { c: <span className="num">{dataCurta(p.proxima)}</span> },
        { c: p.estado === 'aprovado' || p.lancado > 0 ? <span className={Number(p.saldo) < 0 ? 'atras' : undefined}>{reais(p.saldo)}</span> : '', r: true },
        { c: reais(p.valor), r: true },
      ],
      valor: reais(p.valor),
      sub: <><span>Pedido {p.numero}{p.proxima ? ` · ${dataCurta(p.proxima)}` : ''}</span>{chip}</>,
    };
  };
  const sel = pg.id ? (q.data ?? []).find(p => p.id === pg.id) : undefined;
  return (
    <>
      <div className="f-pag">
        <Cab t="Pedidos de compra">
          {(pg.filtro || pg.busca) && <button className="btn t" onClick={pg.limpar}>Limpar filtro</button>}
          {eu?.escreve && <button className="btn p" onClick={() => abrir('novo')}><Ic n="add" s={18} />Novo pedido</button>}
        </Cab>
        <Tiles itens={G.map(([k, r, cor, e]) => {
          const it = todos.filter(p => e.includes(p.estado));
          return { k, r, cor, n: it.length, v: k === 'aprovado' && it.length ? `saldo ${reais(it.reduce((a, p) => a + Math.max(0, Number(p.saldo)), 0))}` : it.length && k !== 'fim' ? reais(soma(it)) : undefined, alerta: k === 'recusado' };
        })} on={pg.filtro} mudar={pg.mudarFiltro} />
        {q.isLoading ? <Carregando /> : q.error ? <Vazio t={mensagemErro(q.error)} />
          : !grupos.some(g => todos.some(p => g[3].includes(p.estado))) ? <Vazio t={pg.busca || pg.filtro ? 'Nada encontrado.' : 'Nenhum pedido de compra em andamento.'} limpar={pg.busca || pg.filtro ? pg.limpar : undefined} />
          : <>
              <Colunas cols={COLS} rot={ROT} />
              {grupos.map(([k, nome, cor, e]) => {
                const it = todos.filter(p => e.includes(p.estado));
                return <Grupo key={k} nome={nome} cor={cor} linhas={it.map(linha)} total={k === 'fim' ? undefined : reais(soma(it))} sel={pg.id} abrir={pg.abrir} cols={COLS} />;
              })}
            </>}
      </div>
      {pg.id && (sel
        ? <GavetaPedido key={pg.id} p={sel} fechar={pg.fechar} alterar={() => abrir('alterar')} lancar={() => nav(`/titulos?novo=1&pedido=${sel.id}`)} />
        : <Gaveta titulo="Pedido de compra" fechar={pg.fechar}>{q.isLoading ? <Carregando /> : <Vazio t="Não encontrado ou sem acesso." />}</Gaveta>)}
      {janela === 'novo' && <NovoPedido fechar={() => abrir(null)} salvo={id => nav(`/pedidos/${id}${semJanela()}`)} />}
      {janela === 'alterar' && pg.id && <NovoPedido id={pg.id} fechar={() => abrir(null)} salvo={() => abrir(null)} />}
    </>
  );
}

function GavetaPedido({ p, fechar, alterar, lancar }: { p: Pedido; fechar: () => void; alterar: () => void; lancar: () => void }) {
  const qc = useQueryClient();
  const dq = useQuery({ queryKey: ['pedido', p.id], queryFn: () => rpc<PedidoDetalhe | null>('pedido', { p_id: p.id }) });
  const d = dq.data;
  const [confirmar, setConfirmar] = useState(false);
  const encerrar = useMutation({
    mutationFn: () => rpc<string>('encerrar_pedido', { p_id: p.id }),
    onSuccess: () => { for (const k of ['pedidos', 'pedido', 'previsoes', 'aprovacoes']) qc.invalidateQueries({ queryKey: [k] }); setConfirmar(false); },
  });
  const pag = pagDoBanco(d?.pagamento);
  const dc = useDecisao('pedido', p.id);
  const ativo = p.estado !== 'encerrado' && p.estado !== 'cancelado';
  const pe = confirmar ? <>
    {encerrar.error ? <span className="lt-erro"><Ic n="warn" s={18} />{mensagemErro(encerrar.error)}</span>
      : <span className="sec peq esp">{p.lancado > 0 ? 'O saldo que sobrou não se usa mais.' : 'Sem nota lançada, o pedido é cancelado.'} As previsões em aberto saem do fluxo de caixa. Não se desfaz.</span>}
    <button className="btn t" onClick={() => { setConfirmar(false); encerrar.reset(); }}>Voltar</button>
    <button className="btn p" onClick={() => encerrar.mutate()} disabled={encerrar.isPending}>{encerrar.isPending ? 'Encerrando…' : p.lancado > 0 ? 'Encerrar o pedido' : 'Cancelar o pedido'}</button>
  </> : dc?.pe;
  return (
    <Gaveta titulo={p.fornecedor ?? p.descricao} sub={<Chip t={ESTADO[p.estado][0]} c={ESTADO[p.estado][1]} />} fechar={fechar} pe={pe}>
      {ativo && p.posso_alterar && !confirmar && (
        <div className="lt-lin" style={{ flexWrap: 'wrap' }}>
          {p.estado === 'aprovado' && p.posso_alterar && <button className="btn p sm" onClick={lancar}><Ic n="doc" s={18} />Lançar nota deste pedido</button>}
          {p.posso_alterar && <button className="btn sm" onClick={alterar}><Ic n="edit" s={18} />Alterar</button>}
          {p.posso_alterar && <button className="btn t sm" onClick={() => setConfirmar(true)}>{p.lancado > 0 ? 'Encerrar' : 'Cancelar pedido'}</button>}
        </div>
      )}
      <div>
        <div className="big num">{reais(p.valor)}</div>
        <div className="sec">Pedido {p.numero}{d ? ` · ${data(d.data)}` : ''}</div>
      </div>
      {!confirmar && dc?.bloco}
      {p.estado === 'aprovacao' && p.aprovado_antes && <Alerta c="at" t="Alterado depois de aprovado: a versão nova espera aprovação. Até lá, as previsões da versão aprovada continuam valendo." />}
      {p.estado === 'recusado' && <Alerta c="cr" t={`Recusado${recusa(d) ? `: ${recusa(d)}` : ''}. Altere o pedido para mandar de novo.`} />}
      {pagaOutro(pag, d?.fornecedor?.documento) && <Alerta c="cr" t={`Paga a outra pessoa, não ao fornecedor: ${pag?.excecao}`} />}
      {Number(p.saldo) < 0 && <Alerta c="at" t={`As notas passaram do pedido em ${reais(-Number(p.saldo))}.`} />}
      <Kv l={[
        ['Descrição', p.descricao],
        ['Lançado em notas', p.lancado > 0 ? reais(p.lancado) : null],
        ['Saldo', p.estado === 'aprovado' || p.lancado > 0 ? reais(p.saldo) : null],
        ['Notas do pedido', p.estado === 'aprovado' ? (p.dispensa ? 'Não passam de novo pela aprovação: quem pediu atesta o recebimento' : 'Passam pela aprovação de sempre') : null],
        ['Falta aprovar', p.estado === 'aprovacao' ? p.esperando : null],
        ['Como paga', d ? (textoPag(pag) ?? 'Não informado') : null],
        ['Empresa', p.empresa],
        ['Previsões em aberto', d?.previsoes_abertas || null],
        ['Lançado por', p.lancado_por && `${p.lancado_por} · ${dataHora(p.criado_em)}`],
      ]} />
      {dq.isLoading ? <Carregando /> : dq.error ? <Alerta c="cr" t={mensagemErro(dq.error)} /> : d && <>
        <Secao t={`Itens (${d.itens.length})`}>
          {d.itens.map((i, n) => <Li key={n} a={i.descricao} c={`${Number(i.quantidade).toLocaleString('pt-BR', { maximumFractionDigits: 4 })}${i.unidade ? ` ${i.unidade}` : ''} × ${reais(i.preco_unitario)}`} b={reais(i.valor)} />)}
        </Secao>
        <Secao t={d.parcelas.length > 1 ? `${d.parcelas.length} parcelas` : 'Pagamento previsto'}>
          {d.parcelas.map(x => <Li key={x.numero} a={data(x.data)} b={reais(x.valor)} />)}
        </Secao>
        <Secao t="Onde entra">
          {d.rateio.map((r, n) => <Li key={n} a={r.area ?? 'Sem centro'} c={r.natureza_nome} b={`${Number(r.percentual).toLocaleString('pt-BR', { maximumFractionDigits: 4 })}%`} />)}
        </Secao>
        <AnexosDoPedido pedido={p.id} anexos={d.anexos ?? []} mexer={Boolean(d.posso_tirar_anexo)} acrescentar={d.posso_alterar} />
        {d.alcadas.length > 0 && (
          <Secao t={p.estado === 'aprovado' ? 'Quem aprovou' : 'Quem aprova'}>
            {d.alcadas.map((a, n) => (
              <Li key={n} a={<>{a.area}{a.natureza ? <span className="sec"> · {a.natureza}</span> : null}{a.dispensa && <> <Chip t="Dispensa as notas" c="ok" /></>}</>}
                c={a.vagas.map(v => v.voto ? `${v.vaga}: ${v.voto.aprovado ? 'aprovou' : 'recusou'}${v.voto.por && v.voto.por !== v.vaga ? ` (${v.voto.por})` : ''} em ${dataCurta(v.voto.em)}` : `${v.vaga}: falta`).join(a.paralelo ? ' · ' : ', depois ')} />
            ))}
          </Secao>
        )}
        {d.titulos.length > 0 && (
          <Secao t="Notas lançadas">
            {d.titulos.map(t => <Li key={t.id} a={<Link to={`/titulos/${t.id}`}>{t.documento ?? 'Título'}</Link>} c={<>{data(t.emissao)} · <Chip t={ETAPA[t.etapa][0]} c={ETAPA[t.etapa][1]} /></>} b={reais(t.valor)} />)}
          </Secao>
        )}
      </>}
    </Gaveta>
  );
}

const recusa = (d?: PedidoDetalhe | null) => d?.alcadas.flatMap(a => a.vagas).find(v => v.voto && !v.voto.aprovado)?.voto?.justificativa ?? null;
