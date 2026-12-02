// O selo "recebedor não confere" (Moises, 20/11/2026: "mesmo se aprovado com justificativa aquele processo deve ter um
// alerta em toda sua vida até o pagamento mostrando a todos que não bate o recebedor com o fornecedor"). Quem decide é
// o banco (erp.recebedor_divergente): chave CPF/CNPJ de outra pessoa, PIX copia e cola ou boleto sem o fornecedor
// conferido como quem recebe; some quando o título é pago ou cancelado.
import { useQuery } from '@tanstack/react-query';
import { Alerta, Chip } from '../components/Comum';
import { rpc } from './supabase';

/** Os títulos a pagar com o recebedor que não bate, que a pessoa vê (chave ['titulos', …]: recarrega com a lista). */
export function useDivergentes(): Map<string, string[]> {
  const q = useQuery({ queryKey: ['titulos', 'recebedores-divergentes'], queryFn: () => rpc<{ id: string; motivos: string[] }[]>('recebedores_divergentes') });
  return new Map((q.data ?? []).map(d => [d.id, d.motivos]));
}

// o motivo do tomador (Moises, 26/11/2026: tomador fora da empresa do título, com a justificativa) vem no mesmo selo
const doTomador = (m: string) => m.startsWith('Tomador da nota');

export function SeloRecebedor({ motivos }: { motivos?: string[] }) {
  if (!motivos?.length) return null;
  const rec = motivos.some(m => !doTomador(m)), tom = motivos.some(doTomador);
  return <span title={motivos.join('\n')} style={{ display: 'inline-flex', gap: 4 }}>
    {rec && <Chip t="Recebedor não confere" c="cr" />}{tom && <Chip t="Tomador diferente" c="cr" />}</span>;
}

export function AlertaRecebedor({ motivos }: { motivos?: string[] | null }) {
  if (!motivos?.length) return null;
  const rec = motivos.some(m => !doTomador(m)), tom = motivos.some(doTomador);
  const titulo = rec && tom ? 'Quem recebe não é o fornecedor conferido, e o tomador da nota não é a empresa do título.'
    : rec ? 'Quem recebe não é o fornecedor conferido.' : 'O tomador da nota não é a empresa do título.';
  return <Alerta c="cr" t={<><b>{titulo}</b> Fica marcado até o pagamento.{motivos.map(m => <span key={m} style={{ display: 'block' }}>{m}</span>)}</>} />;
}

// O selo "credor novo" (S-140, Moises, 20/11/2026): o credor nunca teve outro título que foi ao Sienge ou foi pago. Quem
// decide é o banco (erp.credor_novo). Serve para quem aprova olhar com mais cuidado o cadastro (documento e nome).
/** Os títulos a pagar de credor novo que a pessoa vê, com o dia do cadastro do credor. */
export function useCredoresNovos(): Map<string, string> {
  const q = useQuery({ queryKey: ['titulos', 'credores-novos'], queryFn: () => rpc<{ id: string; desde: string }[]>('credores_novos') });
  return new Map((q.data ?? []).map(d => [d.id, d.desde]));
}

const dia = (d: string) => d.split('-').reverse().join('/');

export function SeloCredorNovo({ desde }: { desde?: string | null }) {
  return desde ? <span title={`Cadastrado em ${dia(desde)}, sem pagamento anterior pelo sistema`}><Chip t="Credor novo" c="at" /></span> : null;
}

export function AlertaCredorNovo({ desde }: { desde?: string | null }) {
  if (!desde) return null;
  return <Alerta c="at" t={<><b>Credor novo.</b> Cadastrado em {dia(desde)} e sem pagamento anterior pelo sistema. Confira se o CPF/CNPJ é mesmo do fornecedor antes de aprovar.</>} />;
}

// O selo "Credor PJ" (Moises, 2/12/2026: "Cadastro aberto, selo Credor PJ"): o credor é pessoa PJ (pessoas.restrita).
// O cadastro dela é aberto e a despesa comum (reembolso, passagem) aparece no centro; a remuneração vai na natureza
// restrita, que só o master e os designados veem, e o banco recusa as naturezas de remuneração para o credor PJ.
// 'sem_classe' é o credor do Sienge que ninguém classificou ainda: o banco o trata como PJ até classificar.
export type CredorPj = 'pj' | 'sem_classe';
/** Os títulos abertos com credor PJ que a pessoa vê. */
export function useCredoresPj(): Map<string, CredorPj> {
  const q = useQuery({ queryKey: ['titulos', 'credores-pj'], queryFn: () => rpc<{ id: string; pj: CredorPj }[]>('credores_pj') });
  return new Map((q.data ?? []).map(d => [d.id, d.pj]));
}

export function SeloCredorPj({ pj }: { pj?: CredorPj | null }) {
  if (!pj) return null;
  return pj === 'pj'
    ? <span title="O credor recebe como PJ. Aqui só entram despesas que não são remuneração."><Chip t="Credor PJ" c="ro" /></span>
    : <span title="Credor sem classificação: até classificar, vale a regra do PJ."><Chip t="Credor sem classificação" c="at" /></span>;
}

export function AlertaCredorPj({ pj }: { pj?: CredorPj | null }) {
  if (!pj) return null;
  return <Alerta c="at" t={<><b>{pj === 'pj' ? 'Credor PJ.' : 'Credor sem classificação.'}</b> {pj === 'pj'
    ? 'Este título é uma despesa comum do PJ (reembolso, por exemplo). Salário e as demais naturezas de pessoal não entram para ele.'
    : 'Ninguém classificou este credor ainda; até lá, ele segue a regra do PJ: salário e as demais naturezas de pessoal não entram para ele.'}</>} />;
}
