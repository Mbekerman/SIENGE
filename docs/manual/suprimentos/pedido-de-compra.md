# Pedido de compra

[← Sumário](../README.md)

> ✅ No sistema: as cinco partes juntadas em 2/dez/2026 (PRs #159 a #163). Falta a tela das alçadas do pedido.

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

✅ Parte 2, no sistema (PR #160, juntado em 2/dez/2026; ⏳ a tela das alçadas ainda não existe, ver "As telas"): o pedido passa pelas **alçadas do pedido**. Elas são configuração de dinheiro: a AF ou a AD pedem a mudança, quem aprova o pedido de mudança é escolhido só pelo master, e o master muda direto (Moises, 15/nov/2026).

- ✅ A regra vale por **divisão do centro**, em qualquer nível. Também pode valer para o centro inteiro ou para todos os centros. Ela pode valer para todas as naturezas ou só para uma natureza, e nesse caso vale também para as naturezas abaixo dela (Moises, 2/dez/2026).
- Cada regra tem faixas de valor. Cada faixa diz:
  - quem aprova: um papel (gestor da área, diretor da área, AF, AO, AD) ou uma **pessoa pelo nome**;
  - se a aprovação é em sequência ou em paralelo;
  - se o **título** que vier do pedido aprovado nela **fica dispensado** de nova aprovação (ver "O título do pedido").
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

## O título do pedido

✅ Parte 3, no sistema (PR #161, juntado em 2/dez/2026; telas na parte 4, PR #162).

- ✅ O título do pedido puxa do pedido o fornecedor, a empresa, o rateio, a forma de pagamento e as parcelas, e mostra quanto já foi lançado e o saldo (Moises, 2/dez/2026). Um pedido pode ter vários títulos, e cada um desconta do saldo.
- ✅ O título **fica dispensado** da aprovação quando a faixa do pedido aprovado marca a dispensa e **tudo** isto vale (Moises, 2/dez/2026):
  - é o mesmo fornecedor do pedido;
  - toda linha do rateio do título está no rateio do pedido (mesmo núcleo, centro, divisão e natureza) e nenhuma linha fica sem centro;
  - a nota não passa do saldo do pedido, em cada linha do rateio;
  - a nota tem o arquivo anexado;
  - a forma de pagamento é a aprovada no pedido;
  - a conferência do boleto e do PIX não acusa nada (ela roda sempre, com ou sem dispensa);
  - o pedido não é do PJ.
- 🟡 O percentual de cada linha pode mudar de um título para outro, como na conta recorrente: uma entrega parcial pode ir só para parte do rateio (leitura da equipe).
- 🟡 Também precisa valer (proposta da equipe):
  - a regra de hoje para cada linha do título também dispensa, porque a reclassificação muda a natureza sem refazer a aprovação do pedido;
  - o título não voltou de revisão (o reenvio segue as faixas).
- ✅ Faltando qualquer condição, o título segue as faixas de aprovação de sempre. Vale a regra mais exigente (Moises, 2/dez/2026).
- ✅ **Ateste de recebimento**: o título dispensado só fica aprovado quando outra pessoa, que não lançou o título, confirma que recebeu (Moises, 2/dez/2026).
  - 🟡 Quem confirma (escolha da equipe): quem lançou o pedido. Se foi essa pessoa que lançou o título, confirma o gestor do centro.
  - Recusar o recebimento exige motivo e cancela o título, como qualquer recusa de título (Moises, 14/nov/2026). Quem atesta também pode pedir revisão em vez de recusar.
  - Sem ninguém que possa confirmar, vai ao master, com o aviso.
  - Depois da dispensa, a forma de pagamento do título não muda, a não ser na revisão (e o título revisado segue as faixas).
- 🟡 Tolerância da nota acima do pedido: começa em zero (proposta da equipe). É configuração de dinheiro, na regra da alçada: a AF ou a AD pedem a mudança.
- ✅ O pedido conta no acumulado do mês pelas parcelas, e o título conta só o que passa delas (Moises, 2/dez/2026). Isso já acontece desde a parte 1: as previsões do pedido contam pelo saldo, e a nota do pedido consome essas previsões.

## As telas

✅ Parte 4, no sistema (PR #162, juntado em 2/dez/2026).

**Suprimentos › Compras › Pedidos de compra** (menu da esquerda; antes ficava em Financeiro › Contas a pagar, mudado a pedido do Moises em 2/dez/2026) lista os pedidos em quatro grupos: Em aprovação, Recusados, Aprovados (com o saldo que falta lançar) e Encerrados e cancelados (escondidos, aparecem pelo quadro de cima). O pedido alterado depois de aprovado mostra o selo **Alterado**.

![Pedidos de compra](../imagens/suprimentos/pedidos.png)

**Novo pedido** abre a janela com a empresa, o fornecedor, a descrição, a data, os itens (descrição, unidade, quantidade e preço; o valor de cada um e o total se calculam), as parcelas, onde entra e como paga. "Adicionar parcela" põe a próxima 30 dias depois da última e "Dividir igual" reparte o total. As parcelas precisam somar o total para enviar. Sem a forma de pagamento, a tela avisa que as notas do pedido não ficam dispensadas.

![Novo pedido](../imagens/suprimentos/novo-pedido.png)

Clicar no pedido abre a ficha: valor, lançado em notas, saldo, como paga, itens, parcelas, onde entra, quem aprova (com o voto de cada vaga e se a alçada dispensa as notas) e as notas já lançadas. Os botões:

- **Lançar nota deste pedido** abre o Lançar título já com a empresa, o fornecedor, o rateio, a forma de pagamento do pedido e as previsões dele marcadas. No alto, a faixa diz o número, o saldo e se a nota fica dispensada.
  - ✅ **Quem recebe a nota** fica preso à empresa do pedido e não se troca (Moises, 8/dez/2026): a nota de um pedido é sempre da empresa dele, e o banco já recusava outra. Quem não lança na empresa ou nas áreas do pedido vê o aviso de que não lança a nota dele, e só aparece o botão para quem pode alterar o pedido.
- **Alterar** reabre a janela. 🟡 Altera o master ou quem lança em todas as linhas do rateio do pedido, a mesma regra das contas recorrentes (escolha da equipe). Ver "O que muda depois de aprovado".
- **Encerrar** (com nota lançada) ou **Cancelar pedido** (sem nota): pede confirmação, tira as previsões em aberto do fluxo de caixa e não se desfaz.

![Nota do pedido](../imagens/suprimentos/nota-do-pedido.png)

O pedido em aprovação se aprova em **Suprimentos**, não no Financeiro (Moises, 8/dez/2026): quem tem a vez vê o pedido na **caixa Para aprovar do perfil** (clique na sua foto, no canto de cima) e, ao abrir o pedido, a gaveta dele já mostra **Aprovar** e **Recusar**, com a justificativa da recusa ali mesmo. O pedido também aparece na lista completa da caixa ("Abrir a lista") com o tipo "Pedido de compra", uma linha por pedido; o clique nele abre a gaveta do pedido em Suprimentos. A nota dispensada aparece lá como **Ateste**, só para quem atesta: o botão é "Atestar o recebimento", e a ficha explica que o título veio do pedido aprovado. Pedido e ateste não entram em "Vencem esta semana" nem em "Vencidos".

![Ateste do recebimento](../imagens/suprimentos/ateste.png)

🟡 A tela das **alçadas do pedido** (as regras por divisão e natureza, com as faixas e a dispensa) ainda não existe, como a das alçadas do título. Até lá, a regra é gravada no banco a pedido da AF ou da AD, com o ok do master.

### Anexos do pedido

✅ O pedido aceita vários anexos (orçamento, proposta, contrato, foto), cada um com uma descrição (Moises, 8/dez/2026).

- No **Novo pedido**, a seção Anexos tem "Adicionar anexo": cada arquivo entra com um campo de descrição, que é opcional (até 500 caracteres). Os anexos sobem antes e se ligam ao pedido quando ele é gravado. Se a gravação do pedido passa e a dos anexos falha, a tela avisa e o botão vira "Anexar de novo", sem gravar o pedido duas vezes.
- Na ficha do pedido, a seção **Anexos** lista os arquivos com a descrição; clicar baixa.

![Anexos do pedido](../imagens/suprimentos/pedido-anexos.png)

- Arquivos aceitos: PDF, XML, JPEG e PNG, os mesmos do título. O anexo do pedido não é lido pela IA e não conta como o arquivo da nota: a nota do pedido continua precisando do próprio arquivo para ficar dispensada.
- ✅ Até o primeiro voto, quem lança no pedido muda a descrição e tira anexos. Depois do primeiro voto, o que entrou fica como está (é o que os aprovadores viram) (proposta da equipe, mantida pelo Moises em 8/dez/2026).
- ✅ Anexo novo pode entrar a qualquer hora enquanto o pedido está ativo, por quem pode alterar o pedido, sem refazer a aprovação, porque não muda valor nem rateio (proposta da equipe, mantida pelo Moises em 8/dez/2026).
- Vê o anexo quem vê o pedido. Anexo de pedido do PJ só o master e os designados veem.

## A nota que acha o pedido sozinha

✅ Parte 5, no sistema (PR #163, juntado em 2/dez/2026).

Ao subir a nota no **Lançar título**, o sistema procura o número do pedido escrito nela: no campo do pedido da NF-e ou, no texto da nota, "Pedido BKM nº 11", "Pedido 11", "Nº do pedido 11" e parecidos. Achando, o pedido aparece em primeiro lugar em "De onde vem esta nota?", com o motivo "número do pedido na nota", e já vem escolhido: a tela se preenche pelo pedido, como em "Lançar nota deste pedido", e a faixa diz o número, o saldo e se a nota fica dispensada.

![Nota que achou o pedido](../imagens/suprimentos/nota-com-pedido.png)

- Só entra o pedido **aprovado**, ativo e do **mesmo fornecedor** da nota. O número de um pedido de outro fornecedor não traz nada (a nota pode ter citado o pedido errado), nem quando o CNPJ da nota não está cadastrado. Só quando a leitura não achou o CNPJ de quem emitiu, o número sugere o pedido, com o aviso "fornecedor não lido", para conferir.
- Sem o número na nota, os pedidos aprovados do fornecedor que ainda têm saldo aparecem na lista, como os contratos, para a pessoa escolher.
- O pedido aparece uma vez só: as previsões dele não aparecem separadas, porque escolher o pedido já marca as previsões.
- Escolher outro processo, ou "Nenhum destes", desliga o pedido da nota. A nota aberta por "Lançar nota deste pedido" continua presa àquele pedido.
- É só sugestão: quem lança confere, e o banco decide de novo a ligação e a dispensa ao lançar.
- 🟡 A caixa de notas recebidas (as notas que chegam sozinhas da Receita e da prefeitura) ainda não tem tela; quando tiver, a mesma procura vale para ela.

## O que vem depois

1. A tela das alçadas do pedido.

Já decidido para essas partes (Moises, 2/dez/2026):

- ✅ Se duas regras se chocam, vale a mais exigente.
