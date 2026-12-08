// O que cada aviso do tempo real relê (lib/aoVivo.ts). Separado para ser testado sem o Supabase.
import type { QueryClient } from '@tanstack/react-query';

/** O que se relê para cada assunto. Chaves do TanStack Query, pelo primeiro termo. */
export const RELER: Record<string, string[]> = {
  aprovar: ['aprovacoes', 'titulos', 'titulo', 'previsoes', 'previsoes_para_nota', 'contratos', 'conta',
    'pedidos', 'pedido', 'rastro'],
};

/** Relê as consultas do assunto; "acesso" (ou assunto desconhecido) relê tudo, porque o que a pessoa vê mudou. */
export function reler(qc: QueryClient, assuntos: Iterable<string>) {
  const chaves = new Set<string>();
  for (const a of assuntos) {
    const lista = RELER[a];
    if (!lista) { qc.invalidateQueries(); return; }
    for (const k of lista) chaves.add(k);
  }
  for (const k of chaves) qc.invalidateQueries({ queryKey: [k] });
}
