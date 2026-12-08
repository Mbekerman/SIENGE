// Aprovar na gaveta do próprio item (Moises, 8/12/2026): ao abrir um título, previsão, conta recorrente ou pedido de
// compra que está em aprovação e é a vez de quem abriu, os botões Aprovar e Recusar já aparecem ali, sem passar pelo
// Para aprovar. A vez vem do banco (api.aprovacoes, a mesma lista da caixa de aprovações) e a decisão é api.decidir.
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { useEffect, useState, type ReactNode } from 'react';
import { Alerta, Ic } from './Comum';
import { reais } from '../lib/format';
import { mensagemErro, rpc } from '../lib/supabase';
import type { Aprovacao, TipoAprovacao } from '../lib/tipos';

/** O que relê depois de uma decisão (as listas e as gavetas que mostram a situação do item). */
export const RELER_DECISAO = ['aprovacoes', 'titulos', 'previsoes', 'contratos', 'pedidos', 'pedido', 'titulo', 'rastro'];
const RES: Record<string, string> = {
  aprovado: 'Aprovado.', pendente: 'Sua aprovação foi registrada. Falta a próxima fase.', recusado: 'Recusado. Quem lançou foi avisado.',
  revisao: 'Voltou para quem lançou ajustar.',
};

/** Tudo o que espera aprovação e a pessoa vê (com "é a sua vez?"). Uma consulta só, para a caixa e para as gavetas. */
export function useAprovacoes() {
  // reserva do tempo real (lib/aoVivo.ts): sem o Realtime, relê a cada 60 s
  return useQuery({ queryKey: ['aprovacoes'], queryFn: () => rpc<Aprovacao[]>('aprovacoes'), refetchInterval: 60_000 });
}

/** Endereço da gaveta do item no módulo dele: o pedido de compra abre em Suprimentos, o resto no Financeiro. */
export function enderecoItem(a: Pick<Aprovacao, 'tipo' | 'id'>) {
  return `/${a.tipo === 'titulo' ? 'titulos' : a.tipo === 'previsao' ? 'previsoes' : a.tipo === 'pedido' ? 'pedidos' : 'contratos'}/${a.id}`;
}

const rateado = (a: Aprovacao) => a.parte != null && Number(a.parte) !== Number(a.valor);

/**
 * Decisão na gaveta do item. Devolve o bloco do corpo (aviso e justificativa) e os botões do pé, ou nada quando não
 * é a vez de quem abriu. Título com rateio em mais de uma área da pessoa: decide uma parte por vez, na ordem da lista.
 */
export function useDecisao(tipo: TipoAprovacao, id: string | undefined): { bloco: ReactNode; pe: ReactNode } | null {
  const q = useAprovacoes();
  const qc = useQueryClient();
  const vez = (q.data ?? []).filter(a => a.tipo === tipo && a.id === id && a.vez);
  const a = vez[0];
  const [modo, setModo] = useState<'recusar' | 'revisao' | null>(null);
  const [just, setJust] = useState('');
  const [tentou, setTentou] = useState(false);
  const [feito, setFeito] = useState<string | null>(null);
  const decidir = useMutation({
    mutationFn: (d: 'aprovar' | 'recusar' | 'revisao') => rpc<string>('decidir', {
      p_tipo: a!.tipo, p_id: a!.id, p_decisao: d, p_justificativa: d === 'aprovar' ? null : just.trim(), p_centro: a!.centro_id, p_divisao: a!.divisao_id,
    }),
    onSuccess: r => {
      setModo(null); setJust(''); setTentou(false); setFeito(RES[r] ?? 'Decisão registrada.');
      for (const k of RELER_DECISAO) qc.invalidateQueries({ queryKey: [k] });
    },
  });
  // outra gaveta aberta na mesma página: começa do zero
  useEffect(() => { setModo(null); setJust(''); setTentou(false); setFeito(null); decidir.reset(); }, [tipo, id]);
  if (!a) return feito ? { bloco: <div className="dec-ok" role="status"><Ic n="check" s={18} />{feito}</div>, pe: null } : null;
  const parte = a.area ? `a parte de ${a.area.split(' › ')[0]}` : 'esta parte';
  const erro = decidir.error ? <span className="lt-erro"><Ic n="warn" s={18} />{mensagemErro(decidir.error)}</span> : <span className="esp" />;
  const confirmar = () => { setTentou(true); if (modo && just.trim()) decidir.mutate(modo); };
  const pe = modo ? <>
    {erro}
    <button className="btn t" onClick={() => { setModo(null); setTentou(false); decidir.reset(); }}>Voltar</button>
    <button className="btn p" onClick={confirmar} disabled={decidir.isPending}>{decidir.isPending ? 'Enviando…' : modo === 'recusar' ? 'Recusar' : 'Pedir ajuste'}</button>
  </> : <>
    {erro}
    <button className="btn" onClick={() => { setFeito(null); setModo('recusar'); }}>Recusar</button>
    {a.tipo === 'titulo' && !a.ateste && <button className="btn t" onClick={() => { setFeito(null); setModo('revisao'); }}>Pedir ajuste</button>}
    <button className="btn p apr-ok" onClick={() => { setFeito(null); decidir.mutate('aprovar'); }} disabled={decidir.isPending}>
      {decidir.isPending ? 'Aprovando…' : a.ateste ? 'Atestar o recebimento' : rateado(a) ? `Aprovar ${parte}` : 'Aprovar'}
    </button>
  </>;
  const bloco = <>
    {feito && <div className="dec-ok" role="status"><Ic n="check" s={18} />{feito}</div>}
    <div className="dec-vez">
      <Ic n="info" s={18} />
      <span>{a.ateste ? 'É a sua vez de atestar o recebimento.' : `É a sua vez de aprovar${rateado(a) ? ` ${parte}: ${reais(a.parte ?? a.valor)}` : ''}.`}
        {vez.length > 1 && ` Depois, mais ${vez.length - 1} parte${vez.length > 2 ? 's' : ''} sua${vez.length > 2 ? 's' : ''}.`}</span>
    </div>
    {a.ateste && <Alerta c="at" t={`Este título veio do ${a.ateste}, já aprovado: não passa pela alçada. Confirme só que o produto ou o serviço foi entregue como pedido.`} />}
    {modo && (
      <label className="apr-just">
        <span>{modo === 'recusar' ? 'Por que recusa?' : 'O que precisa ajustar?'}</span>
        <textarea className={`lt-in ${tentou && !just.trim() ? 'err' : ''}`} rows={4} autoFocus value={just} onChange={e => setJust(e.target.value)}
          placeholder={modo === 'recusar' ? 'Quem lançou recebe este texto.' : 'Volta para quem lançou, com este pedido.'} />
        {tentou && !just.trim() && <span className="campo-msg">{modo === 'recusar' ? 'A recusa pede a justificativa.' : 'Diga o que ajustar.'}</span>}
      </label>
    )}
  </>;
  return { bloco, pe };
}
