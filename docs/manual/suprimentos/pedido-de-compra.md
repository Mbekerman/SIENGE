# Pedido de compra

[← Sumário](../README.md)

> 🟡 Banco no PR #159, ainda não juntado; telas na parte 4. Esta página descreve as regras que o banco vai seguir (parte 1 de 5, 2/dez/2026).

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

🟡 Provisório (escolha da equipe para a parte 1, até a parte 2): por enquanto o pedido passa pela mesma aprovação do cadastro de contrato: o **gestor de cada centro** do rateio e a **AF ou a AD**. Quem lançou ou alterou o pedido não aprova; o master aprova tudo de uma vez. As regras por divisão e natureza, com aprovadores escolhidos pelo nome, chegam na parte 2.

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
