// O que as funções do esquema api devolvem (migration 20261118000500_api_telas.sql). Escrito à mão.

export interface Eu {
  id: string; nome: string; papel: 'diretor' | 'gestor' | 'analista' | 'leitura'; administrador: boolean;
  master: boolean; escreve: boolean; listas: ('AF' | 'AO' | 'AD')[];
}

export type EtapaTitulo = 'rascunho' | 'aprovacao' | 'recusado' | 'revisao' | 'aprovado' | 'sienge' | 'erro_sienge' | 'pago' | 'cancelado';

export interface Titulo {
  id: string; tipo: string; etapa: EtapaTitulo; fornecedor: string; fornecedor_documento: string | null; documento: string | null;
  numero: string | null; emissao: string; competencia: string; valor: number; vencimento: string | null; parcelas: number;
  areas: string | null; empresa: string | null; lancado_por: string | null; lancado_em: string; aprovacao_pendente: string | null;
  sienge_id: number | null; meu: boolean;
}

export interface ParcelaDetalhe {
  numero: number; vencimento: string; valor: number; saldo: number | null; forma: 'pix' | 'boleto' | 'ted' | null;
  ted?: { banco: string; agencia: string; agencia_digito: string | null; conta: string; conta_digito: string; conta_tipo: 'corrente' | 'poupanca'; titular_documento: string; excecao: string | null } | null;
  /** os avisos da forma de pagamento desta parcela (erp.avisos_forma_pagamento) */
  avisos?: string[] | null;
  pix_tipo: string | null; pix_chave: string | null; boleto_linha: string | null; pix_excecao: string | null; pix_copia_cola?: string | null;
  pix_copia_cola_recebedor?: { chave: string | null; url: string | null; nome: string | null } | null; pix_copia_cola_excecao?: string | null;
  pix_copia_cola_conferido?: { cpf_cnpj: string | null; nome: string | null; banco: string | null; valor: number | null; em: string } | null;
  boleto_conferido?: { cpf_cnpj: string | null; nome: string | null; valor: number | null; vencimento: string | null; em: string } | null; boleto_excecao?: string | null;
}

/* api.titulo: a linha da lista mais o detalhe; ali `parcelas` é a lista das parcelas, não a contagem. */
export interface TituloDetalhe extends Omit<Titulo, 'parcelas'> {
  descricao: string | null;
  nota: { tipo: string; numero: string; serie: string | null; emissao: string; valor_bruto: number; caucao: number | null;
          retencoes: { imposto: string; valor: number; vencimento: string | null }[] } | null;
  parcelas: ParcelaDetalhe[];
  rateio: { nucleo: string | null; area: string | null; natureza: string | null; percentual: number; valor: number }[];
  aprovacoes: { area: string | null; lista: string | null; aprovado: boolean; justificativa: string | null; por: string | null; em: string }[];
  etiquetas: string[];
  previsoes: { id: string; valor: number; data_prevista: string }[];
  sienge_erro: string | null;
  /** o que não bate entre quem recebe e o fornecedor, até o pagamento (erp.recebedor_divergente) */
  recebedor_divergente?: string[];
  /** dia do cadastro do credor quando ele nunca teve título que foi ao Sienge ou foi pago (erp.credor_novo) */
  credor_novo?: string | null;
  /** o credor é PJ ('pj') ou ainda sem classificação ('sem_classe'), tratado como PJ (erp.credor_pj) */
  credor_pj?: 'pj' | 'sem_classe' | null;
}

export type AprovacaoPrevisao = 'aprovada' | 'esperando' | 'cancelada';
export interface Previsao {
  id: string; origem: string; situacao: 'aberta' | 'consumida' | 'cancelada' | 'encerrada'; aprovacao: AprovacaoPrevisao;
  fornecedor: string | null; natureza: string | null; area: string | null; nucleo: string | null; empresa: string | null;
  competencia: string; data_prevista: string; valor: number; saldo: number | null; descricao: string | null;
  contrato_id: string | null; contrato: string | null; sienge_id: number | null; lancado_por: string | null; meu: boolean;
}

export interface Contrato {
  id: string; tipo: 'contrato' | 'assinatura' | 'consumo'; situacao: 'ativo' | 'encerrado' | 'cancelado'; aprovado: boolean | null;
  fornecedor: string | null; numero: string | null; descricao: string; inicio: string; fim: string | null;
  periodicidade: string | null; valor_periodo: number | null; valor_total: number | null; dia_vencimento: number | null;
  instalacao: string | null; faixa_mensal: number | null; teto_anual: number | null;
  areas: string | null; naturezas: string | null; empresa: string | null; previsoes_abertas: number; lancado_por: string | null; meu: boolean; posso_alterar: boolean;
}
/** O cadastro de uma conta para alterar (api.conta): o rateio vem com a divisão de último nível. */
export interface ContaCadastro {
  id: string; empresa: string; tipo: Contrato['tipo']; numero: string | null; descricao: string; fornecedor: FornecedorBusca | null;
  inicio: string; fim: string | null; periodicidade: string | null; valor_periodo: number | null; valor_total: number | null; dia_vencimento: number | null;
  caucao_percentual: number | null; instalacao: string | null; faixa_mensal: number | null; teto_anual: number | null; situacao: string;
  rateio: { nucleo: string | null; centro: string | null; divisao: string | null; natureza: string; percentual: number }[];
  /** previsão mês a mês (vazio = valor igual) e o primeiro mês que ainda muda (nulo = todos) */
  meses: { mes: string; valor: number }[]; trava_antes: string | null;
  /** como paga (nulo = não informado) */
  pagamento: import('../pages/ComoPaga').PagGravado | null;
}

/** Rastro do título (api.titulo_rastro): de onde veio, quem aprovou, o que mudou, os anexos, o contrato e o fornecedor. */
export interface Rastro {
  origem: {
    compromisso: { id: string; tipo: string; numero: string | null; descricao: string; inicio: string; fim: string | null;
                   valor_total: number | null; valor_periodo: number | null; periodicidade: string | null; situacao: string; lancado_por: string | null } | null;
    nota: { tipo: string; numero: string; serie: string | null; emissao: string; valor_bruto: number; lancada_por: string | null; lancada_em: string | null } | null;
    previsoes: { id: string; sienge: string | null; data_prevista: string; valor: number; aprovada_por: string | null }[];
    substitui: { numero: string | null; motivo: string | null } | null;
  };
  aprovacoes: { rodada: number; area: string | null; fase: number; lista: string; aprovado: boolean; justificativa: string | null; por: string | null; em: string; origem: string }[];
  rodada_atual: number;
  alteracoes: { rodada: number; area: string | null; motivo: string; pedida_por: string | null; pedida_em: string; resposta: string | null;
                reenviada_por: string | null; reenviada_em: string | null; ajustes: { campo: string; antes: string | null; depois: string | null }[] }[];
  historico: { em: string; por: string | null; texto: string }[];
  anexos: { id: string; nome: string; tipo_mime: string; tamanho: number; descricao?: string | null; lido?: boolean; enviado_por: string | null; enviado_em: string }[];
  contrato: { tipo: string; numero: string | null; descricao: string; valor_total: number | null; valor_periodo: number | null; periodicidade: string | null;
              lancado: number; pago: number; saldo: number | null;
              titulos: { id: string; documento: string | null; competencia: string; valor: number; etapa: EtapaTitulo; pago_em: string | null; este: boolean }[] } | null;
  fornecedor: { nome: string; documento: string | null; email: string | null; telefone: string | null; endereco: string | null; desde: string | null;
                contas: { descricao: string }[]; titulos: number; total_12m: number; pago_total: number; contratos_ativos: number;
                ultimos: { id: string; documento: string | null; emissao: string; valor: number; etapa: EtapaTitulo; area: string | null; este: boolean }[] };
}

// Lançar título (migration 20261119000200_api_lancar_titulo.sql)
export interface OpcoesLancamento {
  empresas: { id: string; nome: string; razao_social: string; documento: string | null; nucleos: { id: string; nome: string; centros: string[]; /** últimos níveis em que a pessoa lança (api.lancamento_opcoes, 25/11/2026) */ divisoes?: string[] }[] }[];
  centros: { id: string; nome: string; divisoes: { id: string; caminho: string }[] }[];
  etiquetas: { id: string; nome: string }[];
}
export interface NaturezaLancavel { id: string; codigo: string | null; caminho: string; restrita: boolean; remuneracao?: boolean }
export interface FornecedorBusca { id: string; nome: string; nome_fantasia: string | null; documento: string | null; tipo: 'fisica' | 'juridica'; pj?: 'pj' | 'sem_classe' | null }
export interface PrevisaoParaNota {
  id: string; data_prevista: string; competencia: string; valor: number; saldo: number; descricao: string | null;
  natureza: string | null; area: string | null; contrato: string | null; compromisso_id: string | null; sienge: string | null; aprovada: boolean | null;
}

// Para aprovar (migration 20261119000500_api_aprovar.sql): uma linha por alçada pendente (título e previsão) ou por contrato
export type TipoAprovacao = 'titulo' | 'previsao' | 'contrato' | 'pedido';
export interface Aprovacao {
  tipo: TipoAprovacao; id: string; centro_id: string | null; divisao_id: string | null; area: string | null;
  /** valor que cabe a esta alçada quando o título ou a previsão tem rateio; nulo no contrato */
  parte: number | null; valor: number; fornecedor: string | null; descricao: string | null; data: string | null; empresa: string | null;
  lancado_por: string | null; lancado_em: string | null; esperando: string | null;
  /** é a vez de quem vê; `motivo` diz por que não (a mesma mensagem que a decisão daria) */
  vez: boolean; motivo: string | null;
  /** o voto é o ateste do recebimento do título dispensado pelo pedido: "Pedido 12" (migration 20261202000400) */
  ateste: string | null;
}

// Leitor de notas (servicos/leitor): o que volta de POST /anexos. A Leitura é a mesma de servicos/leitor/leitura.ts.
export interface Leitura {
  origem: 'xml' | 'ia' | 'texto'; modelo?: string; formato?: string;   // texto: a prévia do boleto (servicos/leitor › mandarPrevia)
  tipo?: 'nfe' | 'nfse' | 'fatura' | 'boleto' | 'iptu' | 'itbi' | 'darf' | 'darm' | 'dare' | 'recibo' | 'outro';
  emitente?: { documento?: string; nome?: string }; tomador?: { documento?: string; documento_mascara?: string; nome?: string };
  numero?: string; serie?: string; chave_acesso?: string; emissao?: string; competencia?: string;
  valor?: number; valor_liquido?: number;
  retencoes?: { iss?: number; irrf?: number; inss?: number; pis?: number; cofins?: number; csll?: number };
  descricao?: string;
  parcelas?: { numero?: string; vencimento?: string; valor?: number; pix_copia_cola?: string }[];
  boletos?: { linha: string; valida: boolean; valor?: number; vencimento?: string; banco?: string;
              conferido_asaas?: { ok: boolean; valor?: number; vencimento?: string; beneficiario?: string; beneficiario_documento?: string; erro?: string } }[];
  pix?: { chave?: string; copia_e_cola?: string };
  consumo?: { instalacao?: string; referencia?: string; vencimento?: string };
  avisos?: string[];
}
/** api.identificar_nota (migration 20261119000400_erp_anexos.sql) */
export interface Identificacao {
  empresa: { id: string; nome: string; razao_social: string; documento: string } | null;
  fornecedor: { id: string; nome: string; documento: string | null; fornecedor: boolean } | null;
  nota_repetida: { documento_id: string; titulo_id: string | null; tipo: string; numero: string; serie: string | null; emissao: string; valor: number; situacao: string }[];
  candidatos: { tipo: 'previsao' | 'contrato' | 'pedido'; id: string; compromisso_id: string | null; compromisso_tipo: string | null; numero: string | null;
                descricao: string | null; valor: number | null; data: string | null; empresa_id: string; pontos: number; motivos: string[];
                rateio: { nucleo: string; centro: string; divisao: string | null; natureza: string; percentual: number }[] }[];
  pagamento: { forma: 'pix' | 'boleto'; pix_tipo: 'cpf_cnpj' | 'email' | 'telefone' | 'aleatoria' | null; pix_chave: string | null; de_titulo: string } | null;
}
export interface ResultadoLeitor {
  anexo: { id: string; nome: string; tipo_mime: string; tamanho: number };
  repetido_em: { documento_id: string; tipo: string; numero: string; emissao: string; valor: number; titulo_id: string | null }[];
  leitura: Leitura | null;
  erro_leitura?: string;
  pede_senha?: boolean;   // PDF com senha que os CNPJs das empresas não abriram
  identificacao: Identificacao | null;
  previa?: boolean;       // a primeira resposta do boleto, só com o texto e o Asaas; a leitura completa vem em seguida
}

// Cadastros › Empresas (migration 20261123001000_erp_empresa_apelido.sql): o apelido é o nome no sistema; sem ele, a razão social
export interface Empresa {
  id: string; apelido: string | null; razao_social: string; documento: string | null;
  tipo: 'holding' | 'incorporadora' | 'construtora' | 'spe' | 'outra'; ativa: boolean; posso_apelido: boolean;
}

/* Poder de configuração de quem está logado num tipo (migration 20261130000100): pedir (espera aprovação) e fazer direto. */
export interface PoderTipo { pedir: boolean; direto: boolean }
/* api.centros_arvore (migrations 20261128000100 e 20261130000100): os troncos (centros), os galhos (divisões) e o que se pode fazer. */
/* api.previa_mover (migration 20261201000200): se o galho tem lançamento e quem ganha e perde visão com a mudança. */
export interface PreviaMover { em_uso: boolean; ganham: string[]; perdem: string[] }

export interface ArvoreCentros {
  pode: { centro: PoderTipo; divisao: PoderTipo; ligar: PoderTipo; naturezas: boolean; master: boolean };
  centros: { id: string; nome: string; ativo: boolean; nucleos: string[]; naturezas: string[] }[];
  divisoes: { id: string; centro: string; mae: string | null; nome: string; ativa: boolean; nivel: number; naturezas: string[] }[];
  pedidos: {
    id: string; tabela: 'divisoes' | 'nucleo_centros' | 'centros_custo'; operacao: 'incluir' | 'alterar';
    dados: { id: string; nome?: string; ativa?: boolean; ativo?: boolean; centro_custo_id?: string; mae_id?: string | null; nucleo_economico_id?: string; ligado?: boolean; naturezas?: string[]; recriar?: boolean };
    antes: { nome: string; ativa?: boolean; ativo?: boolean; mae_id?: string | null } | null; motivo: string; pedida_por: string | null; meu: boolean; pedida_em: string;
    minimo: number; votos: number; posso_decidir: boolean; aprovacao: string;
  }[];
  nucleos: { id: string; nome: string; empresa: string | null }[];
  naturezas: { id: string; mae: string | null; nome: string; codigo: string | null; caminho: string; folha: boolean; ativa: boolean; nivel: number }[];
  modelos: { id: string; nome: string; naturezas: string[] }[];
}

/* api.poderes (migration 20261130000100, só o master): os tipos com o mínimo de aprovações e as marcas de cada pessoa. */
export type TipoPoder = 'centros' | 'nucleos' | 'divisoes' | 'naturezas' | 'ligar_centro';
export interface Marcas { pedir: boolean; direto: boolean; aprovar: boolean }
export interface Poderes {
  tipos: { tipo: TipoPoder; rotulo: string; minimo: number; aprovadores: number; em_uso: boolean }[];
  pessoas: { id: string; nome: string; papel: string; ativo: boolean; administrador: boolean; poderes: Partial<Record<TipoPoder, Marcas>> }[];
}

/* Pedido de compra (migrations 20261202000100 a 20261202000400): a lista (api.pedidos) e o detalhe (api.pedido). */
export type EstadoPedido = 'aprovacao' | 'aprovado' | 'recusado' | 'encerrado' | 'cancelado';
export interface Pedido {
  id: string; numero: string; estado: EstadoPedido; aprovado_antes: boolean; fornecedor: string | null; descricao: string;
  valor: number; lancado: number; saldo: number; proxima: string | null; empresa: string | null; areas: string | null; naturezas: string | null;
  dispensa: boolean; esperando: string | null; lancado_por: string | null; criado_em: string; meu: boolean; posso_alterar: boolean;
}
export interface PedidoDetalhe {
  id: string; numero: string; empresa: string; empresa_nome: string | null; descricao: string; data: string; situacao: string;
  estado: EstadoPedido; versao: number; aprovado_antes: boolean; valor: number; lancado: number; saldo: number;
  fornecedor: FornecedorBusca | null;
  rateio: { nucleo: string | null; centro: string | null; divisao: string | null; natureza: string; percentual: number; area: string | null; natureza_nome: string | null }[];
  itens: { descricao: string; unidade: string | null; quantidade: number; preco_unitario: number; valor: number }[];
  parcelas: { numero: number; data: string; valor: number }[];
  pagamento: import('../pages/ComoPaga').PagGravado | null;
  dispensa: boolean;
  alcadas: { area: string; natureza: string | null; origem: string; paralelo: boolean; dispensa: boolean; falta_aprovadores: boolean; valor: number;
             vagas: { vaga: string; voto: { aprovado: boolean; em: string; justificativa: string | null; por: string | null } | null }[] }[];
  titulos: { id: string; valor: number; emissao: string; etapa: EtapaTitulo; situacao: string; documento: string | null }[];
  previsoes_abertas: number; lancado_por: string | null; criado_em: string; alterado_por: string | null; meu: boolean; posso_alterar: boolean;
  anexos: AnexoPedido[]; posso_tirar_anexo: boolean;
}
export interface AnexoPedido { id: string; nome: string; tipo_mime: string; tamanho: number; descricao: string | null; enviado_por: string | null; enviado_em: string }
