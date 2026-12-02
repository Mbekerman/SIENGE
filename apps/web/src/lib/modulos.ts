// Árvore de navegação do ERP: módulo (menu lateral) › submódulo (coluna ao lado do menu) › abas da página.
// Lista de módulos do passo 1 (doc de telas de 8/11/2026). Submódulo sem `to` ainda não existe e aparece apagado.
import type { NomeIcone } from './icones';

export type Sub = { r: string; to?: string; rotas?: string[]; filhos?: { r: string; to: string }[] };
export type Modulo = { k: string; r: string; ic: NomeIcone; subs: Sub[] };

export const MODULOS: Modulo[] = [
  { k: 'inicio', r: 'Início', ic: 'casa', subs: [] },
  {
    k: 'fin', r: 'Financeiro', ic: 'money', subs: [
      { r: 'Para aprovar', to: '/aprovar', rotas: ['/aprovar'] },
      { r: 'Contas a pagar', to: '/contas-a-pagar', rotas: ['/contas-a-pagar', '/titulos', '/previsoes'], filhos: [
        { r: 'Visão geral', to: '/contas-a-pagar' }, { r: 'Títulos', to: '/titulos' }, { r: 'Previsões', to: '/previsoes' }] },
      { r: 'Recebimento de notas' },
      { r: 'Retenções' },
      { r: 'Plano financeiro' },
    ],
  },
  // Suprimentos (Moises, 2/12/2026): pedidos de compra no subgrupo Compras e as contas recorrentes no Contratos
  {
    k: 'sup', r: 'Suprimentos', ic: 'caixa', subs: [
      { r: 'Compras', to: '/pedidos', rotas: ['/pedidos'], filhos: [{ r: 'Pedidos de compra', to: '/pedidos' }] },
      { r: 'Contratos', to: '/contratos', rotas: ['/contratos'], filhos: [{ r: 'Contas recorrentes', to: '/contratos' }] },
    ],
  },
  { k: 'cad', r: 'Cadastros', ic: 'lista', subs: [{ r: 'Empresas', to: '/empresas', rotas: ['/empresas'] }, { r: 'Fornecedores' }, { r: 'Centros e divisões', to: '/centros', rotas: ['/centros'] }, { r: 'Naturezas' }] },
  { k: 'rel', r: 'Relatórios', ic: 'grafico', subs: [{ r: 'Contas a pagar' }] },
  { k: 'adm', r: 'Admin', ic: 'escudo', subs: [{ r: 'Pessoas e acessos' }, { r: 'Poderes de configuração', to: '/poderes', rotas: ['/poderes'] }, { r: 'Alçadas' }, { r: 'Notificações' }] },
];

/** Módulo e submódulo da rota atual. */
export function ondeEstou(caminho: string): { m?: Modulo; s?: Sub } {
  for (const m of MODULOS) for (const s of m.subs) if (s.rotas?.some(r => caminho.startsWith(r))) return { m, s };
  return {};
}
