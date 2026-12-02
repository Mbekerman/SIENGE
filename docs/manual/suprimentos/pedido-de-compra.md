# Pedido de compra

[← Sumário](../README.md)

> ✅ Banco no PR #159, juntado em 2/dez/2026. ⏳ Telas na parte 4. Esta página descreve as regras que o banco já segue (parte 1 de 5).

## Para que serve

O pedido de compra registra uma compra antes de o serviço ou o material chegar. Aprovado, ele vira as previsões de pagamento no fluxo de caixa do ERP BKM e, enquanto o Sienge roda em paralelo, os títulos de previsão (PRV) lá.

Ele roda só no ERP BKM: o pedido não vai para o Sienge.

## O que o pedido tem

- **Número:** o sistema põe sozinho, em sequência, para todo o grupo. Peça ao fornecedor que escreva **PEDIDO BKM** e o número na nota (na NF-e, no campo do pedido; na NFS-e, no texto).
- **Fornecedor, empresa, descrição e valor.**
- **Itens:** descrição, unidade, quantidade e preço unitário. Os itens somam o valor do pedido.
- **Parcelas:** a data prevista de cada pagamento e o valor. As parcelas também somam o valor do pedido.
- **Onde entra:** núcleo, centro, divisão e natureza, como em qualquer lançamento (pode ser rateado).
- **Forma de pagamento**, se quiser: a mesma do cadastro das contas recorrentes.

## Aprovação

✅ Decidido (Moises, 2/dez/2026): o pedido aprovado vira previsão no fluxo de caixa e PRV no Sienge.

✅ Parte 2, no sistema (PR #160, juntado em 2/dez/2026; ⏳ sem tela ainda): o pedido passa pelas **alçadas do pedido**. Elas são configuração de dinheiro: a AF ou a AD pedem a mudança, quem aprova o pedido de mudança é escolhido só pelo master, e o master muda direto (Moises, 15/nov/2026).

- ✅ A regra vale por **divisão do centro**, em qualquer nível. Também pode valer para o centro inteiro ou para todos os centros. Ela pode valer para todas as naturezas ou só para uma natureza, e nesse caso vale também para as naturezas abaixo dela (Moises, 2/dez/2026).
- Cada regra tem faixas de valor. Cada faixa diz:
  - quem aprova: um papel (gestor da área, diretor da área, AF, AO, AD) ou uma **pessoa pelo nome**;
  - se a aprovação é em sequência ou em paralelo;
  - se o **título** que vier do pedido aprovado nela **fica dispensado** de nova aprovação. As condições da dispensa entram na parte 3.
- 🟡 Qual regra vale (proposta da equipe): para cada linha do rateio, vale a regra mais próxima. O sistema sobe da divisão da linha até o centro e, de lá, às regras gerais. Em cada nível, a regra da natureza vem antes da regra de todas as naturezas.
- 🟡 Sem nenhuma regra do pedido, valem as faixas de aprovação do título de hoje, sem dispensa (proposta da equipe).
- ✅ Se o pedido cai em mais de uma regra, cada uma aprova a sua parte, e o pedido só fica aprovado quando todas aprovarem. Assim vence sempre a mais exigente.
- ✅ Contra o fracionamento, a faixa é escolhida pelo maior destes dois valores: o valor inteiro do pedido, ou a soma dos pedidos ativos ou já encerrados do mesmo fornecedor na mesma divisão, lançados nos últimos 30 dias (encerrar um pedido não o tira da soma dos seguintes).
- ✅ Linha sem centro: aprovam AF e AO, ou a AD sozinha, como no título (Moises, 18/nov/2026).
- ✅ Pedido com natureza do PJ: só o master ou um designado aprova (Moises, 18/nov/2026), e esse pedido nunca dispensa o título (Moises, 2/dez/2026).
- ✅ A regra usada fica **gravada no pedido** quando ele fica completo. Mudar a regra depois não mexe no pedido já lançado. Uma versão nova do pedido usa a regra do dia.
- ✅ Quem lançou ou alterou o pedido não aprova (Moises, 7/nov/2026). O master aprova tudo de uma vez (Moises, 14/nov/2026). Cada pessoa aprova uma vaga por alçada.
- 🟡 Recusar exige motivo e vale para a versão inteira, e o pedido só volta à aprovação depois de alterado (como no contrato; escolha da equipe).
- ✅ Vaga sem ninguém que possa aprovar: o pedido vai ao master, com o aviso do motivo (Moises, 15/nov/2026).
- Toda mudança nas regras gera aviso.

Só se aprova o pedido completo: itens e parcelas somando o valor e o rateio em 100%.

## O que muda depois de aprovado

| Mudança | Volta para a aprovação? |
| --- | --- |
| Aumentar o valor | Sim |
| Trocar o fornecedor, a empresa ou a caução | Sim |
| Mudar o rateio (menos a natureza, que muda pela reclassificação) | Sim |
| Diminuir o valor | Não |
| Mudar datas, parcelas, itens ou a descrição | Não |

Enquanto a versão nova espera aprovação, as previsões da versão aprovada continuam valendo.

## As previsões do pedido

- Uma previsão por parcela e por linha do rateio, no mês da data prevista.
- Contam no acumulado do mês da alçada, como toda previsão aberta.
- Vão ao Sienge como PRV.
- Quando o pedido muda, o sistema refaz só as previsões que mudaram. A que mudou sai do Sienge pela lista de PRV a apagar.
- A nota ligada ao pedido consome as previsões a partir das parcelas mais antigas.
- O que as notas do pedido já consumiram não se mexe.
- A previsão do pedido não se cancela à mão, nem passa pelo "saldo ou saving": quem manda é o pedido. Para tirar uma previsão, diminua, mude ou encerre o pedido.
- Pedido cancelado ou encerrado: a previsão já consumida em parte fica encerrada e o resto é cancelado. Pedido cancelado ou encerrado não volta; lance outro.

## O que vem depois

1. Regras de aprovação por divisão do centro e natureza, com aprovadores pelo nome e a faixa em que o título fica dispensado de aprovação.
2. Título do pedido: puxa tudo do pedido e desconta do saldo.
3. Telas.
4. A nota da caixa casada sozinha com o pedido pelo número.

Já decidido para essas partes (Moises, 2/dez/2026):

- ✅ Na dispensa, o recebimento é confirmado por outra pessoa, não por quem lançou.
- ✅ Se duas regras se chocam, vale a mais exigente.
- ✅ O pedido conta no acumulado do mês pelas parcelas; o título só conta o que passar do pedido. Há também uma janela de 30 dias por fornecedor e divisão, contra o fracionamento de compras.
- 🟡 Proposta: nota acima do valor do pedido tem tolerância zero, ajustável depois.
