# Empresas, sócios e empreendimentos

[← Sumário](../README.md)

## Como o grupo está organizado

✅ **Decidido** (Moises, 7/nov/2026):

- Todo empreendimento tem a sua SPE, sempre um para um.
- Acima da SPE estão os sócios dela: a BKM e, às vezes, outro sócio que responde por uma parte.
- Acima das empresas está a holding (o grupo).

No sistema isso fica assim:

| Cadastro | O que guarda | Regra |
| --- | --- | --- |
| **Empresas** | Holding, BKM Incorporadora e cada SPE, cada uma com seu CNPJ | ✅ Uma lista só para todas. Não existe cadastro separado de "holding": a holding é a empresa que não tem dono dentro do grupo. |
| **Participações** | Quem é sócio de qual empresa, com o percentual, de quando até quando | ✅ A soma dos percentuais vigentes de uma empresa é 100%. Mudar o percentual encerra a linha antiga e abre uma nova, para guardar o histórico. |
| **Empreendimentos** | O produto: nome, SPE, praça, terreno de origem (BKM Terrenos) | ✅ Separado da SPE, mesmo sendo um para um. A SPE é o CNPJ; o empreendimento é o negócio. |
| **Praças e regionais** | Lista fixa | 🟡 Campo com lista, não etiqueta livre (ver abaixo). |
| **Núcleos econômicos** | Um por SPE ou empreendimento, mais o Corporativo (e uma loja, por exemplo) | ✅ Nunca um núcleo por tipo de gasto. Os centros de custo (Marketing, Obra...) ficam dentro do núcleo. Ver [Classificação](../financeiro/classificacao.md). |
| **Etiquetas (tags)** | Agrupamentos livres, como "lançamento 2027" | Para o que não precisa de garantia. |

### Praça e regional: lista, não etiqueta

O Moises sugeriu que praça e regional pudessem ser etiquetas (7/nov/2026). 🟡 A proposta do desenho é que sejam **campos com lista fixa**, porque etiqueta aceita erro de digitação e duplicidade ("SP" e "São Paulo"), e praça serve para relatório, orçamento consolidado e permissão de acesso. Etiquetas ficam para o resto. Falta confirmação explícita.

### Atributos do empreendimento para relatórios

✅ **Decidido** (7/nov/2026): cidade, estado, regional, praça, linha de produto, faixa MCMV e outros atributos ficam **no cadastro do empreendimento**, e não repetidos em cada lançamento. Os relatórios enxergam esses campos como se estivessem em cada linha. A lista de atributos pode crescer: o administrador cria novos. Quando um atributo muda (por exemplo, a faixa MCMV), o sistema guarda a data, para que um relatório do passado mostre o valor da época.

---

✅ **A Muchmore fica fora do ERP** (Moises, 15/nov/2026). Ela é a empresa 1 do Sienge, com os centros SSG, SSB e FCA. Não vira núcleo econômico e o histórico dela não é trazido do Sienge.

## Apelido da empresa

✅ **Pedido do Moises** (23/nov/2026): cada empresa do grupo pode ter um **apelido**, o nome pelo qual o sistema a chama, além da razão social. É como um nome fantasia só para uso interno.

✅ Como ficou no sistema (PR #120, juntado em 23/nov/2026):

- O apelido é opcional, tem de 2 a 40 letras e não se repete entre as empresas. Também não pode ser igual à razão social nem ao nome fantasia de outra empresa do grupo, sem contar maiúsculas. Se for, o sistema avisa "O apelido … é o nome de outra empresa do grupo".
- ✅ O master, a AF, a AD e o administrador dão ou mudam o apelido (Moises, 23/nov/2026). A mudança vale na hora para todos, inclusive o administrador, e fica no histórico. ⏳ Falta o Moises dizer se a mudança feita pelo administrador passa por aprovação, como manda a regra geral do TI de 14/nov.
- ✅ As SPEs começam com o apelido **SPE 0X**, onde X é o número de cada uma: SPE 01 a SPE 08 (Moises, 23/nov/2026). Algumas levam também o nome do empreendimento depois do número, como "SPE 0X - Nome do empreendimento". A BKM Incorporadora e Construtora S.A. fica com o apelido **Matriz**.
- As telas de Títulos, Previsões, Contas recorrentes, a caixa de aprovações, Lançar título e Nova conta mostram o apelido. Empresa sem apelido aparece pela razão social.
- A razão social continua nos documentos, no envio ao Sienge e na conferência de quem recebe o pagamento.

### Tarefa: dar ou mudar o apelido de uma empresa

**Quem faz:** master, AF, AD ou administrador (⏳ a do administrador talvez passe por aprovação).

1. Abra **Cadastros › Empresas**. A lista mostra apelido, razão social, CNPJ e tipo, das empresas ativas e inativas.
2. Toque na empresa. Abre uma gaveta ao lado.
3. Digite o apelido no campo **Apelido**. Ele grava quando você sai do campo ou aperta Enter. Esc volta ao que estava.
4. Para tirar o apelido, apague o campo e saia dele.

![Lista de empresas no computador](../imagens/cadastros/empresas-lista-desktop.png)
![Campo Apelido no computador](../imagens/cadastros/empresas-apelido-desktop.png)
![Lista de empresas no celular](../imagens/cadastros/empresas-lista-celular.png)
![Campo Apelido no celular](../imagens/cadastros/empresas-apelido-celular.png)

## Tarefa: cadastrar uma nova SPE e seu empreendimento

> A parte da empresa já tem tela (1/dez/2026). Sócios, empreendimento, núcleo econômico e a ligação com a empresa do Sienge ⏳ ainda não têm: hoje o TI faz esses passos no banco.

**Para que serve:** criar a empresa e o produto de um novo negócio, normalmente quando um terreno é comprado no BKM Terrenos.

**Quem faz:** ✅ o master, o diretor financeiro (AF) e o diretor administrativo (AD), na hora, sem pedido de aprovação (Moises, 1/dez/2026). O master é avisado de cada empresa criada. Os outros não veem o botão.

**Antes de começar:** o CNPJ da SPE, a razão social e, se tiver, o nome fantasia; o arquivo do certificado A1 e a senha (para o passo seguinte); no Sienge, a empresa e a obra já criadas (a API do Sienge não cria empresa nem obra).

**Passo a passo:**

1. Abra **Cadastros › Empresas** e clique em **Nova empresa**.
2. Informe o CNPJ, a razão social, o nome fantasia (opcional), o tipo (vem marcado **SPE**) e o apelido (opcional; é o nome curto que aparece nas listas, como "SPE 09"; vazio, vale a razão social).
3. Clique em **Criar empresa**. A gaveta da empresa abre: envie o certificado A1 (tarefa abaixo).
4. ⏳ Em **Sócios**, inclua cada sócio (empresa do grupo ou pessoa de fora) com o percentual e a data de início. O total precisa dar 100%.
5. ⏳ Abra **Cadastros › Empreendimentos** e clique em **Novo empreendimento**: escolha a SPE, dê o nome, escolha a praça e, se veio do BKM Terrenos, ligue o terreno de origem; preencha os atributos (cidade, linha de produto, faixa MCMV...).
6. ⏳ Ligue a empresa e a obra correspondentes do Sienge (uma vez só).
7. ⏳ Salve. O núcleo econômico do empreendimento é criado junto, com os centros de custo que valem para ele já ligados.

**O que o sistema confere:** CNPJ válido (dígitos conferidos) e que não seja de outra empresa do grupo; razão social com pelo menos 3 letras; apelido não repetido. Se o CNPJ já está cadastrado como fornecedor, o cadastro dele é aproveitado e passa a ter a razão social digitada. Alguns CNPJs não podem virar empresa do grupo e são recusados com o aviso "Este CNPJ não pode ser usado para uma empresa do grupo. Fale com o master."; o master é avisado de cada tentativa. Um caso comum: o CNPJ já veio do Sienge como credor e o master ainda não o classificou; depois que ele classificar, a criação passa. ⏳ Soma dos sócios igual a 100% e uma SPE com um empreendimento só, quando essas telas existirem.

**E depois?** Com o certificado, a busca de notas começa na rodada seguinte. O empreendimento, quando cadastrado, já pode receber orçamento, compromissos e títulos.

![Nova empresa](../imagens/cadastros/nova-empresa.png)

## Tarefa: enviar ou trocar o certificado digital (A1) da empresa

**Para que serve:** com o certificado A1 da empresa, o sistema busca sozinho, de hora em hora, as notas fiscais que ela recebeu (serviços e produtos). Sem ele, as notas dessa empresa não chegam. Vale para uma SPE nova e para a troca quando o certificado vence.

**Quem faz:** ✅ o master, o diretor financeiro (AF) e o diretor administrativo (AD) (Moises, 1/dez/2026). Os outros veem a situação do certificado, mas não enviam.

**Antes de começar:** o arquivo do certificado A1 da empresa (termina em .pfx ou .p12) e a senha dele. A empresa precisa estar cadastrada, ativa e com o CNPJ.

**Passo a passo:**

1. Abra **Cadastros › Empresas** e clique na empresa.
2. Na seção **Certificado A1**, clique em **Enviar certificado** (ou **Trocar certificado**, se já houver um).
3. Escolha o arquivo e digite a senha do certificado.
4. Clique em **Enviar**. Em alguns segundos aparece "Certificado guardado. O master foi avisado." e a seção mostra o titular e a validade.

**O que o sistema confere:** que você pode enviar; que a senha abre o arquivo; que o certificado é da ICP-Brasil, está no prazo e tem o CNPJ desta empresa; que o arquivo tem a chave do próprio certificado. O arquivo e a senha não ficam guardados no sistema: vão só para o cofre do Google, onde a busca das notas os usa. Por isso a senha nunca aparece de novo, nem para quem enviou.

**E depois?** Na próxima rodada da busca (de hora em hora), a linha **Em uso na busca de notas** passa a "Sim". A partir de 30 dias antes do vencimento, a situação mostra "Vence em N dias"; vencido, mostra "Vencido" e a busca dessa empresa para até a troca.

**Se der errado:**
- "Não consegui abrir o certificado": confira a senha e se o arquivo é o .pfx do A1 (não o .cer).
- "O certificado não é desta empresa": o CNPJ do certificado é de outra empresa. Confira se escolheu a empresa certa na lista.
- "Muitas tentativas": depois de 10 tentativas em 10 minutos, espere alguns minutos.

⏳ Ainda não há tela para criar uma empresa nova: hoje a empresa é criada no cadastro pela equipe do sistema, e só então o certificado pode ser enviado.

## Tarefa: mudar a participação de um sócio

**Passo a passo:**

1. Abra a empresa e vá em **Sócios**.
2. Na linha do sócio, clique em **Alterar participação**.
3. Informe o novo percentual e a data a partir da qual vale.
4. Ajuste os outros sócios para que a soma continue 100% na mesma data.
5. Salve. A linha antiga fica encerrada na véspera e continua no histórico.

**O que o sistema confere:** a soma de 100% em qualquer data; datas sem buraco nem sobreposição para o mesmo sócio.
