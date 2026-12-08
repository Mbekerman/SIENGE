// Novo pedido de compra e alterar pedido (Moises, 2/12/2026; plano aprovado, parte 4): empresa, fornecedor, itens,
// parcelas, onde entra e como paga, gravados numa chamada só (api.salvar_pedido, migration 20261202000400). O valor é a
// soma dos itens e as parcelas têm de somar o mesmo; o banco confere de novo. Mesmo desenho da conta recorrente
// (NovaConta.tsx), com as peças do Lançar título (BuscaFornecedor, LinhaRateio) e o Como paga.
import { useEffect, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Alerta, Carregando, Ic } from '../components/Comum';
import { Popup } from '../components/Rastro';
import { dividir, documento, hojeISO, lerReais, reais } from '../lib/format';
import { mensagemErro, rpc } from '../lib/supabase';
import type { FornecedorBusca, OpcoesLancamento, PedidoDetalhe } from '../lib/tipos';
import { BuscaFornecedor, Campo, LinhaRateio, divisoesDe, juntar, novaLinha, type Linha } from './Lancar';
import { ComoPaga, faltaNoPag, pagDoBanco, pagParaBanco, type Pag } from './ComoPaga';
import { anexosParaBanco, NovosAnexos, subindo, type NovoAnexo } from './PedidoAnexos';

interface Item { k: number; descricao: string; unidade: string; qtd: string; preco: string }
interface Parc { k: number; data: string; valor: string }
let seq = 1;
const novoItem = (): Item => ({ k: seq++, descricao: '', unidade: '', qtd: '1', preco: '' });
const novaParc = (data = '', valor = ''): Parc => ({ k: seq++, data, valor });
const lerNum = lerReais;
/** "1,5", "5.000" ou "1.234,5" → número (ponto é milhar, vírgula é decimal, como a tela mostra); vazio ou inválido →
 *  null (a quantidade aceita até 4 casas). */
const lerQtd = (s: string): number | null => {
  const t = s.replace(/[^\d,.]/g, '').replace(/\./g, '').replace(',', '.');
  if (!t) return null;
  const n = Number(t);
  return Number.isFinite(n) ? Math.round(n * 10000) / 10000 : null;
};
const centavos = (v: number) => Math.round(v * 100);
const valorItem = (i: Item) => { const q = lerQtd(i.qtd), p = lerNum(i.preco); return q && p ? Math.round(q * p * 100) / 100 : null; };
const qtdTxt = (n: number) => n.toLocaleString('pt-BR', { maximumFractionDigits: 4 });
const daqui = (d: string, dias: number) => { const x = new Date(`${d}T12:00:00`); x.setDate(x.getDate() + dias); return x.toISOString().slice(0, 10); };

export function NovoPedido({ id, fechar, salvo }: { id?: string; fechar: () => void; salvo: (id: string) => void }) {
  const qc = useQueryClient();
  const op = useQuery({ queryKey: ['lancamento_opcoes'], queryFn: () => rpc<OpcoesLancamento | null>('lancamento_opcoes') });
  const pq = useQuery({ queryKey: ['pedido', id], queryFn: () => rpc<PedidoDetalhe | null>('pedido', { p_id: id }), enabled: Boolean(id) });
  const [empresa, setEmpresa] = useState('');
  const [forn, setForn] = useState<FornecedorBusca | null>(null);
  const [descricao, setDescricao] = useState('');
  const [dataPed, setDataPed] = useState(hojeISO());
  const [itens, setItens] = useState<Item[]>([novoItem()]);
  const [parcs, setParcs] = useState<Parc[]>([novaParc(daqui(hojeISO(), 30))]);
  const [linhas, setLinhas] = useState<Linha[]>([novaLinha()]);
  const [pag, setPag] = useState<Pag | null>(null);
  const [mexeuPag, setMexeuPag] = useState(false);
  const [tentou, setTentou] = useState(false);
  const [anexos, setAnexos] = useState<NovoAnexo[]>([]);
  const [gravado, setGravado] = useState<string | null>(null);

  const c = pq.data;
  useEffect(() => {
    if (!c) return;
    setEmpresa(c.empresa); setForn(c.fornecedor); setDescricao(c.descricao); setDataPed(c.data.slice(0, 10));
    setItens(c.itens.map(i => ({ k: seq++, descricao: i.descricao, unidade: i.unidade ?? '', qtd: qtdTxt(Number(i.quantidade)), preco: reais(Number(i.preco_unitario)) })));
    setParcs(c.parcelas.map(p => novaParc(p.data.slice(0, 10), reais(Number(p.valor)))));
    setLinhas(c.rateio.length ? c.rateio.map(r => ({ ...novaLinha(String(r.percentual)), nucleo: r.nucleo ?? '', centro: r.centro ?? '', divisao: r.divisao ?? '', natureza: r.natureza })) : [novaLinha()]);
    setPag(pagDoBanco(c.pagamento));
  }, [c]);

  const o = op.data;
  const emp = o?.empresas.find(e => e.id === empresa);
  useEffect(() => { if (o && !id && !empresa && o.empresas.length === 1) setEmpresa(o.empresas[0].id); }, [o, id, empresa]);

  const valores = itens.map(valorItem);
  const total = Math.round(valores.reduce<number>((a, v) => a + (v ?? 0), 0) * 100) / 100;
  const pvals = parcs.map(p => lerReais(p.valor));
  const somaParc = Math.round(pvals.reduce<number>((a, v) => a + (v ?? 0), 0) * 100) / 100;
  const somaPct = linhas.reduce((a, l) => a + (Number(l.pct.replace(',', '.')) || 0), 0);
  const mudaI = (k: number, m: Partial<Item>) => setItens(xs => xs.map(x => (x.k === k ? { ...x, ...m } : x)));
  const mudaP = (k: number, m: Partial<Parc>) => setParcs(xs => xs.map(x => (x.k === k ? { ...x, ...m } : x)));
  const muda = (k: number, m: Partial<Linha>) => setLinhas(ls => ls.map(l => (l.k === k ? { ...l, ...m } : l)));
  // divide o total igual entre as parcelas (o centavo que sobra na primeira, como o Sienge)
  const dividirIgual = () => { const v = dividir(total, parcs.length); setParcs(ps => ps.map((p, i) => ({ ...p, valor: reais(v[i]) }))); };
  // com uma parcela só, ela acompanha o total
  useEffect(() => { if (parcs.length === 1 && total > 0) setParcs(ps => [{ ...ps[0], valor: reais(total) }]); }, [total, parcs.length]);

  const itemRuim = (i: Item, v: number | null) => !i.descricao.trim() || !v || v <= 0;
  const falta: string[] = [];
  if (!empresa) falta.push('a empresa');
  if (!forn) falta.push('o fornecedor');
  if (!descricao.trim()) falta.push('a descrição');
  if (itens.some((i, n) => itemRuim(i, valores[n]))) falta.push('a descrição, a quantidade e o preço de cada item');
  if (parcs.some((p, n) => !p.data || !pvals[n] || pvals[n]! <= 0)) falta.push('a data e o valor de cada parcela');
  else if (centavos(somaParc) !== centavos(total)) falta.push(`as parcelas somando ${reais(total)} (estão em ${reais(somaParc)})`);
  if (linhas.some(l => !l.nucleo || !l.centro || !l.natureza || (divisoesDe(o, l.centro).length > 0 && !l.divisao))) falta.push('onde entra, completo');
  else if (Math.abs(somaPct - 100) > 0.00005) falta.push('onde entra somando 100%');
  const faltaPag = faltaNoPag(pag, forn?.documento);
  if (faltaPag.length) falta.push('os dados de como paga');

  const enviar = useMutation({
    mutationFn: () => rpc<string>('salvar_pedido', { p: {
      id: id ?? null, empresa, fornecedor: forn!.id, descricao: descricao.trim(), data: dataPed,
      itens: itens.map(i => ({ descricao: i.descricao.trim(), unidade: i.unidade.trim() || null, quantidade: lerQtd(i.qtd), preco_unitario: lerNum(i.preco) })),
      parcelas: parcs.map((p, n) => ({ data: p.data, valor: pvals[n] })),
      rateio: linhas.map(l => ({ nucleo: l.nucleo, centro: l.centro, divisao: l.divisao || null, natureza: l.natureza, percentual: Number(l.pct.replace(',', '.')) })),
      ...(mexeuPag || !id ? { pagamento: pagParaBanco(pag) } : {}),
    } }),
    onSuccess: novo => { setGravado(novo); ligar.mutate(novo); },
  });
  // os anexos se ligam depois do pedido gravado; se falharem, o pedido já ficou: o botão tenta só os anexos de novo
  const ligar = useMutation({
    mutationFn: async (novo: string) => {
      const xs = anexosParaBanco(anexos);
      if (xs.length) await rpc('anexar_pedido', { p_pedido: novo, p_anexos: xs });
      return novo;
    },
    onSettled: (_r, _e, novo) => {
      for (const k of ['pedidos', 'aprovacoes', 'previsoes']) qc.invalidateQueries({ queryKey: [k] });
      qc.invalidateQueries({ queryKey: ['pedido', novo] });
    },
    onSuccess: novo => salvo(novo),
  });
  const salvar = () => { if (gravado) { ligar.mutate(gravado); return; } setTentou(true); if (!falta.length && !subindo(anexos)) enviar.mutate(); };
  const err = (x: boolean) => (tentou && x ? 'err' : '');

  return (
    <Popup titulo={id ? `Alterar pedido ${c?.numero ?? ''}` : 'Novo pedido de compra'} fechar={fechar} pe={<>
      {ligar.error ? <span className="lt-erro"><Ic n="warn" s={18} />O pedido foi gravado, mas os anexos não entraram: {mensagemErro(ligar.error)}</span>
        : enviar.error ? <span className="lt-erro"><Ic n="warn" s={18} />{mensagemErro(enviar.error)}</span>
        : tentou && falta.length ? <span className="lt-erro"><Ic n="warn" s={18} />Falta {juntar(falta)}.</span>
        : <span className="sec peq esp">Aprovam as alçadas do pedido de cada divisão.</span>}
      <button className="btn t" onClick={fechar}>Cancelar</button>
      <button className="btn p" onClick={salvar} disabled={enviar.isPending || ligar.isPending || subindo(anexos) || !o || (Boolean(id) && !c)}>
        {enviar.isPending || ligar.isPending ? 'Enviando…' : gravado ? 'Anexar de novo' : subindo(anexos) ? 'Enviando arquivos…' : id ? 'Salvar' : 'Enviar para aprovação'}</button>
    </>}>
      {op.isLoading || pq.isLoading ? <Carregando /> : op.error ? <Alerta c="cr" t={mensagemErro(op.error)} />
        : pq.error ? <Alerta c="cr" t={mensagemErro(pq.error)} />
        : !o ? <Alerta c="at" t="Seu papel só permite consulta: você não lança pedidos." />
        : id && !c ? <Alerta c="at" t="Pedido não encontrado ou sem acesso." /> : <>
        <p className="sec lt-intro">{id
          ? 'Aumentar o valor, trocar o fornecedor, a empresa, onde entra ou como paga manda o pedido de novo para aprovação; até lá, a versão aprovada continua valendo. Datas, parcelas e descrição não voltam à aprovação.'
          : 'Aprovado, o pedido vira previsão no fluxo de caixa (e no Sienge). As notas dele puxam tudo daqui.'}</p>

        <section className="lt-sec"><h3>Pedido</h3><div className="kv lt-kv">
          <Campo r="Empresa">
            <select className={`lt-in ${err(!empresa)}`} value={empresa} onChange={e => { setEmpresa(e.target.value); setLinhas([novaLinha()]); }}>
              <option value="">Escolha quem compra</option>
              {o.empresas.map(e => <option key={e.id} value={e.id} title={e.razao_social}>{e.nome}{e.documento ? ` · ${documento(e.documento)}` : ''}</option>)}
            </select>
          </Campo>
          <Campo r="Fornecedor"><BuscaFornecedor v={forn} erro={tentou && !forn} mudar={setForn} /></Campo>
          <Campo r="Descrição"><input className={`lt-in ${err(!descricao.trim())}`} placeholder="Ex.: Brindes da feira de dezembro" value={descricao} onChange={e => setDescricao(e.target.value)} /></Campo>
          <Campo r="Data do pedido"><input type="date" className="lt-in pc-data" value={dataPed} onChange={e => setDataPed(e.target.value)} /></Campo>
        </div></section>

        <section className="lt-sec"><h3>Itens</h3>
          <div className="pc-itens" role="table" aria-label="Itens do pedido">
            <div className="pc-it pc-it-h" role="row"><span>Descrição</span><span>Unid.</span><span className="r">Quantidade</span><span className="r">Preço unitário</span><span className="r">Valor</span><span /></div>
            {itens.map((i, n) => (
              <div key={i.k} className="pc-it" role="row">
                <input className={`lt-in ${err(!i.descricao.trim())}`} aria-label="Descrição do item" placeholder="Descrição" value={i.descricao} onChange={e => mudaI(i.k, { descricao: e.target.value })} />
                <input className="lt-in" aria-label="Unidade" placeholder="un" maxLength={20} value={i.unidade} onChange={e => mudaI(i.k, { unidade: e.target.value })} />
                <input className={`lt-in num r ${err(!lerQtd(i.qtd))}`} inputMode="decimal" aria-label="Quantidade" placeholder="Qtd." value={i.qtd} onChange={e => mudaI(i.k, { qtd: e.target.value })}
                  onBlur={() => { const q = lerQtd(i.qtd); if (q) mudaI(i.k, { qtd: qtdTxt(q) }); }} />
                <input className={`lt-in num r ${err(!lerNum(i.preco))}`} inputMode="decimal" aria-label="Preço unitário" placeholder="R$ 0,00" value={i.preco} onChange={e => mudaI(i.k, { preco: e.target.value })}
                  onBlur={() => { const p = lerNum(i.preco); if (p) mudaI(i.k, { preco: reais(p) }); }} />
                <span className="num r pc-v">{valores[n] != null ? reais(valores[n]) : '—'}</span>
                {itens.length > 1 ? <button className="icb" title="Tirar o item" onClick={() => setItens(xs => xs.filter(x => x.k !== i.k))}><Ic n="lixo" s={18} /></button> : <span />}
              </div>
            ))}
            <div className="pc-it pc-it-t"><button className="btn t sm" onClick={() => setItens(xs => [...xs, novoItem()])}><Ic n="add" s={18} />Adicionar item</button>
              <span className="pc-tot">Total do pedido <b className="num">{reais(total)}</b></span></div>
          </div>
        </section>

        <section className="lt-sec"><h3>{parcs.length > 1 ? `${parcs.length} parcelas` : 'Pagamento previsto'}</h3>
          {parcs.map((p, n) => (
            <div key={p.k} className="lt-lin pc-parc">
              <b className="lt-pn">{parcs.length > 1 ? `${n + 1}ª` : 'Data'}</b>
              <input type="date" className={`lt-in pc-data ${err(!p.data)}`} aria-label="Data prevista do pagamento" value={p.data} onChange={e => mudaP(p.k, { data: e.target.value })} />
              <input className={`lt-in num r pc-pv ${err(!pvals[n])}`} inputMode="decimal" aria-label="Valor da parcela" placeholder="R$ 0,00" value={p.valor}
                disabled={parcs.length === 1} onChange={e => mudaP(p.k, { valor: e.target.value })} onBlur={() => { const v = lerReais(p.valor); if (v != null) mudaP(p.k, { valor: reais(v) }); }} />
              {parcs.length > 1 && <button className="icb" title="Tirar a parcela" onClick={() => setParcs(xs => xs.filter(x => x.k !== p.k))}><Ic n="lixo" s={18} /></button>}
            </div>
          ))}
          <div className="lt-lin" style={{ flexWrap: 'wrap' }}>
            <button className="btn t sm" onClick={() => setParcs(xs => [...xs, novaParc(xs[xs.length - 1]?.data ? daqui(xs[xs.length - 1].data, 30) : '')])}><Ic n="add" s={18} />Adicionar parcela</button>
            {parcs.length > 1 && <button className="btn t sm" onClick={dividirIgual} disabled={!total}>Dividir igual</button>}
            {parcs.length > 1 && <span className={`peq ${centavos(somaParc) !== centavos(total) ? 'lt-erro' : 'sec'}`}>As parcelas somam {reais(somaParc)}{centavos(somaParc) !== centavos(total) ? `; o pedido é ${reais(total)}` : ''}</span>}
          </div>
          <span className="sec peq">Cada parcela vira uma previsão a pagar na data, no fluxo de caixa, quando o pedido for aprovado.</span>
        </section>

        <section className="lt-sec"><h3>Onde entra</h3>
          {!emp ? <p className="sec peq">Escolha a empresa para ver os núcleos.</p> : <>
            {linhas.map(l => <LinhaRateio key={l.k} l={l} pj={Boolean(forn?.pj)} o={o} emp={emp} varias={linhas.length > 1} valor={total || null} tentou={tentou}
              mudar={m => muda(l.k, m)} tirar={() => setLinhas(ls => ls.filter(x => x.k !== l.k))} />)}
            <div className="lt-lin">
              <button className="btn t sm" onClick={() => setLinhas(ls => [...ls, novaLinha(String(Math.max(0, Math.round((100 - somaPct) * 10000) / 10000)))])}><Ic n="add" s={18} />Ratear</button>
              {linhas.length > 1 && <span className={`peq ${Math.abs(somaPct - 100) > 0.00005 ? 'lt-erro' : 'sec'}`}>Soma {somaPct.toLocaleString('pt-BR', { maximumFractionDigits: 4 })}%</span>}
            </div>
          </>}
        </section>

        <section className="lt-sec"><h3>{id ? 'Novos anexos' : 'Anexos'}</h3>
          {id && <span className="sec peq">Os anexos que o pedido já tem ficam na gaveta do pedido.</span>}
          <NovosAnexos xs={anexos} set={setAnexos} />
        </section>

        <ComoPaga p={pag} mudar={x => { setPag(x); setMexeuPag(true); }} doc={forn?.documento} tentou={tentou} />
        {!pag && <span className="nt at">Sem a forma de pagamento, as notas do pedido passam de novo pela aprovação: a dispensa exige que o título pague como o pedido aprovado.</span>}
      </>}
    </Popup>
  );
}
