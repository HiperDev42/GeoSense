# geominer — minerador com geolyzer para OpenComputers: Rebooted

Programa em Lua (OpenOS) para um **Robot** que usa o **Geolyzer** para achar
minérios e minerar só onde vale a pena.

> **Estado atual: fase 1 de 5** — perfil de upgrades, navegação segura,
> energia e volta para a base. A mineração com scan entra na fase 2/3.

| Fase | Conteúdo | Estado |
|---|---|---|
| 1 | Perfil de upgrades, navegação, energia, volta à base | ✅ |
| 2 | Scan com geolyzer (média, filtro por camada, calibração) | ⏳ |
| 3 | Rota entre veios, coleta, descarte de lixo | ⏳ |
| 4 | Grade de estações, persistência da missão, retomada | ⏳ |
| 5 | Instalador e documentação final | ⏳ |

## Hardware

**Obrigatório** (o programa não roda sem):

- Robot com OpenOS instalado no HDD
- Geolyzer Upgrade
- Inventory Upgrade (pelo menos 1)
- Picareta no slot de ferramenta

**Opcional** (o robô detecta sozinho e se adapta):

| Upgrade | O que muda |
|---|---|
| Inventory Controller | descarte de lixo por nome do item (fase 3); acha o baú sozinho no setup |
| Navigation | corrige a posição/direção periodicamente; resolve a direção no setup |
| Generator | queima carvão do inventário quando a energia cai |
| Battery | mais energia = alcance maior (calculado automaticamente) |
| Chunkloader | ligado durante as viagens, desligado no fim |
| Modem / Linked Card | envia status (posição, energia, itens) na porta 4200 |
| Experience | só informativo por enquanto |

Rode `miner info` para ver o que o robô encontrou e em quais modos ele vai operar.

## Montando a base

Vista de cima:

```
          [Charger]
  [Baú]   [ Robô ]  -> (frente)
```

- O robô fica parado ao lado do **Charger** (ligado na energia) e do **baú**.
- Coloque baú e Charger **em "L"** (lados vizinhos), não um de frente para o
  outro: assim o robô descobre sozinho para onde está virado, comparando o
  scan do geolyzer com o que vê girando. Se ficarem opostos, use o
  Navigation Upgrade ou informe a direção com `--facing`.
- O robô **cava um poço logo abaixo da base** e só entra/sai por ele.
  Os blocos em volta da base (baú, Charger e o bloco de cima) são
  protegidos e nunca são quebrados.

## Instalação (manual, até a fase 5)

Copie os arquivos para o HDD do robô mantendo a estrutura:

| Arquivo do projeto | Caminho no robô |
|---|---|
| `src/bin/miner.lua` | `/usr/bin/miner.lua` |
| `src/lib/geominer/*.lua` | `/usr/lib/geominer/` |
| `src/etc/geominer.cfg` | `/etc/geominer.cfg` |

Jeitos de copiar:

- **Singleplayer / servidor próprio:** o HDD do robô é uma pasta em
  `saves/<mundo>/opencomputers/<endereço-do-hdd>/` (veja o endereço com o
  comando `df` no robô). Copie os arquivos direto para lá.
- **Internet Card:** quando o projeto estiver num repositório, use `wget`
  (o instalador automático vem na fase 5).

## Uso

```
miner info                 # upgrades, modos, posição, energia, alcance
miner setup                # com o robô na base: define a origem
miner test 6               # viagem de teste: desce 6, zigue-zague 6x6, volta
miner goto 5 -10 3         # vai até (x, y, z) relativo à base
miner home                 # volta, descarrega e recarrega
miner reset                # apaga o estado salvo
```

Opções do `setup`:

| Opção | Efeito |
|---|---|
| `-y` | não pergunta nada (usa só o que conseguir detectar) |
| `--facing=leste` | informa a direção (norte/sul/leste/oeste — veja com F3) |
| `--chest=tras` | lado do baú: frente/tras/esquerda/direita/cima |
| `--basey=64` | Y absoluto da base (F3), também configurável em `baseY` |

Coordenadas são **relativas à base**, nos eixos do mundo: `x` = leste,
`z` = sul, `y` = cima. Ex.: `miner goto 0 -20 0` desce 20 blocos pelo poço.

## Configuração

Edite `/etc/geominer.cfg` (`edit /etc/geominer.cfg`). Só precisa conter o que
você quer mudar; a lista completa com explicações está em
`/usr/lib/geominer/config.lua`. Principais:

| Chave | Padrão | Para quê |
|---|---|---|
| `baseY` | — | Y absoluto da base (necessário a partir da fase 2) |
| `safety.minAbsY` | -58 | nunca descer abaixo deste Y (bedrock) |
| `energy.reserveFraction` | 0.10 | energia que nunca é gasta |
| `energy.safetyFactor` | 1.5 | margem no custo da volta |
| `tool.minDurability` | 0.05 | volta quando a picareta chegar a 5% |
| `inventory.minFreeSlots` | 1 | volta quando sobrar menos que isso livre |

## Como a volta para a base é decidida

Antes de cada passo o robô verifica:

1. **Energia:** `distância até a base × custo por bloco × 1,5 + reserva`.
   O custo por bloco começa em 30 e é **medido de verdade** a cada passo
   (incluindo cavar), então a estimativa se ajusta ao seu servidor.
2. **Ferramenta** abaixo do mínimo.
3. **Inventário** cheio.

Na base ele descarrega, recarrega até 95%, espera você trocar a picareta se
for preciso, e **retoma a viagem de onde parou**. Destinos que nem com a
bateria cheia dá para ir e voltar são recusados antes de sair.

A posição é salva no disco a cada passo (`/home/geominer/state.dat`), então
depois de um reboot `miner home` ainda sabe voltar. Log em
`/home/geominer/log.txt`.

## Desenvolvimento: simulador

`sim/mock.lua` imita as APIs do OpenComputers (robot, geolyzer, navigation,
generator, inventory controller, chunkloader, modem...) num mundo de blocos
simples. Para rodar os testes (precisa de Lua 5.3):

```bash
lua5.3 sim/tests.lua
```

Ver a saída do robô durante um teste específico:

```bash
SIM_VERBOSE=1 lua5.3 sim/tests.lua "energia baixa"
```

O simulador testa a **lógica**. Coisas que ainda precisam ser confirmadas no
jogo real: custo de energia de cada ação, textos exatos dos erros do robô, e
a ordem dos índices do `geolyzer.scan` no Rebooted (a fase 2 traz o comando
`miner calibrate` para isso).
