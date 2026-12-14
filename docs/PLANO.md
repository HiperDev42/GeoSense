# Plano do projeto — geominer + geosense + geoserver

Mineração com geolyzer para **OpenComputers: Rebooted** (port do OpenComputers
para Minecraft 1.21.1, NeoForge). Tudo em **Lua 5.3 / OpenOS**.

Este documento descreve a arquitetura, os algoritmos e as fases de
implementação. Ele reúne as decisões tomadas até agora; o que ainda precisa
ser confirmado no jogo está na seção 11.

---

## 1. Objetivo

- Robôs que mineram **só onde há minério**, usando o geolyzer para enxergar
  através da rocha.
- Um **servidor central dentro do jogo** (Server no Rack) que mantém o
  conhecimento do mundo, escaneia continuamente com seus próprios geolyzers e
  distribui o trabalho entre vários robôs.
- Uma **lib independente** (`geosense`) de percepção do ambiente com
  geolyzer, reaproveitável em outros projetos (cavernas, lava, vigilância).

## 2. Visão geral

```
                    ┌──────────────────────────────────────┐
  Geolyzers (bloco) │  GEOSERVER (Server no Rack)          │
  ligados por cabo ─┤  • banco: conhecimento do mundo      │
                    │  • agendador de scans contínuos      │
                    │  • veios + reservas (jobs)           │
                    │  • HD: persistência por região       │
                    └───────────────┬──────────────────────┘
                                    │ Wireless Card T2 (+ Relays)
              ┌─────────────────────┼─────────────────────┐
         Robô 1                Robô 2                 Nó sensor (opcional)
   geolyzer + cache local  geolyzer + cache local   computador + geolyzer
   segurança e execução    segurança e execução     + wireless, longe do cabo
```

Princípios:

1. **O servidor é dono do conhecimento** (mapa, o que escanear, quem minera o
   quê).
2. **O robô é dono da segurança** (energia, lava, volta para a base,
   confirmação antes de quebrar). Se o servidor cair, o robô termina com
   segurança e volta para a base, ou continua no modo offline.
3. **Toda observação vale**: geolyzer do servidor, de robô ou de nó sensor
   alimentam o mesmo modelo.
4. **Coordenadas absolutas** (X/Y/Z do F3) em tudo que passa pela rede. Cada
   robô sabe a posição absoluta da sua base (informada no `setup`) e converte.
5. **"Paralelo" no OC é intercalado**: um computador é uma única máquina Lua;
   uma chamada de componente (`scan`, `forward`) trava a máquina até terminar.
   O ganho da separação em serviços é de organização, não de velocidade.

## 3. Hardware

### Servidor
- **Server Tier 3** num Rack: CPU T3, máximo de memória, HDDs ou RAID.
- **Wireless Network Card T2** (até 400 blocos). Relays/Access Points
  aumentam o alcance.
- **Component Bus** se houver muitos geolyzers (cada geolyzer é um componente
  e a CPU tem limite de componentes).

### Geolyzers do servidor
- **Blocos Geolyzer** ligados por cabo, no subsolo da área de mineração.
- Cada um enxerga ~32 blocos em volta (precisão alta perto, baixa longe).
- Bloco não sabe onde está: a posição absoluta de cada um é **registrada uma
  vez** com `geoserver sensors`.

### Nó sensor (opcional)
- Computador simples + geolyzer + wireless, para áreas longe do cabo.

### Robô
O robô monta um **perfil de capacidades** ao iniciar
(`component.isAvailable`, `robot.inventorySize()`, `robot.durability()`,
`computer.maxEnergy()`) e se comporta conforme o que tem.

Obrigatórios (não roda sem):

| Requisito | Como detecta |
|---|---|
| Geolyzer Upgrade | `component.isAvailable("geolyzer")` |
| Inventory Upgrade | `robot.inventorySize() > 0` |
| Picareta equipada | `robot.durability()` não é `nil` |

Opcionais:

| Upgrade | Com ele | Sem ele |
|---|---|---|
| Inventory Controller | descarte de lixo pelo nome do item | descarte por comparação com amostras (`robot.compareTo`) |
| Navigation | corrige posição/direção periodicamente | só contagem de passos, salva em arquivo |
| Generator | queima carvão minerado | volta ao Charger para recarregar |
| Battery | alcance maior (calculado) | alcance pela energia máxima atual |
| Chunkloader | ligado durante as viagens | aviso: área limitada aos chunks carregados |
| Wireless/Modem | modo conectado ao servidor | **modo offline** (robô sozinho) |
| Experience | informativo | — |

**Chunks** precisam estar carregados: servidor, geolyzers e robôs.

## 4. Organização do código

```
src/lib/geosense/            ← LIB INDEPENDENTE (servidor, robô e nó usam)
  interval.lua     regra de leitura: intervalos, interseção, detecção de mudança
  section.lua      ✅ seção 4×4×4 compacta (máscaras de 64 bits + string empacotada)
  world.lua        lógica do conhecimento: observe/get/find, índices, eventos
  store/           ✅ implementado (ver 5.7)
    keys.lua       chaves e índices 0..63
    lru.lua        ordem de uso das regiões
    base.lua       núcleo do store
    memory.lua     MemoryStore: só RAM, limite opcional
    regionfile.lua RegionFile: formato, gravação atômica, recuperação
    fs.lua         adaptador do sistema de arquivos do OpenOS
    disk.lua       DiskStore: cache LRU de regiões + arquivos no HD
  sensor.lua       embrulha um geolyzer + posição → observações absolutas
  calibrate.lua    ordem dos índices e ruído (vem do geominer atual)
  codec.lua        empacotamento binário (string.pack) para disco e rede

src/lib/geonet/              ← protocolo
  proto.lua        tipos de mensagem, sequência, ACK, fragmentação (< 8 KB)
  client.lua       lado do robô/nó: envia observações, consulta, reconecta
  server.lua       lado do servidor: sessões, assinaturas de área

src/lib/geoserver/           ← programa do servidor
  main.lua         laço principal (rede ↔ scans)
  db.lua           fachada do banco: world + store + jobs
  sensors.lua      geolyzers conectados e suas posições registradas
  scheduler.lua    prioridade do próximo scan
  veins.lua        agrupamento de candidatos em veios (incremental)
  jobs.lua         reservas com prazo, atribuição para robôs
  ui.lua           tela de status

src/lib/geominer/            ← robô (já existe: nav, base, profile, inv, ...)
  power.lua        energia (recriado na fase 0)
  ores.lua         perfis de dureza por camada (classificador)
  path.lua         A* no cache local
  worker.lua       ciclo: pedir job → ir → confirmar → minerar → reportar
  offline.lua      modo sozinho, sem servidor
```

Regra de dependência:

```
geosense  ←  geonet  ←  geoserver
    ↑           ↑
    └───────────┴────  geominer
```

`geosense` não conhece ninguém; por isso é reaproveitável.

## 5. Conhecimento de mundo (o "banco de dados")

### 5.1 Camadas

| Camada de banco | Arquivo | Papel |
|---|---|---|
| Regra de um bloco | `geosense/interval.lua` | como se conhece um bloco (`[lo, hi]`) |
| Registro | `geosense/section.lua` | 64 blocos numa estrutura compacta (formato na 5.4) |
| Motor (lógica) | `geosense/world.lua` | `observe`, `get`, `find`, índices, eventos de mudança |
| Armazenamento | `geosense/store/*.lua` | onde os bytes ficam: RAM ou HD (com cache) |
| Fachada | `geoserver/db.lua` | API única para os serviços do servidor |
| Acesso remoto | `geonet/server.lua` | leituras/escritas dos robôs pela rede |

A instância que vale é a do **geoserver**. O robô tem um `world` pequeno e
descartável (cache da vizinhança); em caso de dúvida, vale o servidor.

### 5.2 Responsabilidades: `world` × `store`

O `world` sabe o que um bloco **significa**; o `store` é o **almoxarifado**:
guarda seções, traz para a RAM o que é pedido, tira da RAM o que não é usado
e grava no HD. O store não interpreta a seção: usa só `section.encode/decode`
e os contadores do resumo.

| | `world` | `store` |
|---|---|---|
| Sabe o que é intervalo e mudança de bloco | ✅ | ❌ |
| Dispara eventos e mantém índices | ✅ | ❌ |
| Sabe onde e como os bytes ficam | ❌ | ✅ |
| Cache, descarte, gravação em disco | ❌ | ✅ |

### 5.3 Hierarquia de coordenadas

```
bloco   (x, y, z)                                   coordenada absoluta do mundo
seção   (sx, sy, sz) = (x//4, y//4, z//4)           4×4×4 blocos  = 64 blocos
região  (rx, ry, rz) = (sx//4, sy//4, sz//4)        4×4×4 seções  = 16³ blocos

chave da seção     = um inteiro: x e z com 24 bits cada, y com 16 bits
índice na seção    i = (x%4) + 4·(z%4) + 16·(y%4)       → 0..63
índice na região   j = (sx%4) + 4·(sz%4) + 16·(sy%4)    → 0..63
```

`//` e `%` do Lua arredondam para baixo, então coordenadas negativas funcionam
sem caso especial. Ex.: bloco (13, -42, 7) → `lx=1, ly=2, lz=3` → `i = 45`.

**Por que 4×4×4:** 64 blocos é ao mesmo tempo o limite de uma chamada do
`geolyzer.scan` e o número de bits de um inteiro do Lua 5.3. Um scan preenche
exatamente uma seção, e cada pergunta de sim/não sobre ela cabe num número.

### 5.4 Formato da seção (64 blocos)

#### Numeração dos blocos

```
 ly=0 (embaixo)       ly=1                 ly=2                 ly=3 (em cima)
   x→ 0  1  2  3        0  1  2  3           0  1  2  3           0  1  2  3
z=0   0  1  2  3       16 17 18 19          32 33 34 35          48 49 50 51
z=1   4  5  6  7       20 21 22 23          36 37 38 39          52 53 54 55
z=2   8  9 10 11       24 25 26 27          40 41 42 43          56 57 58 59
z=3  12 13 14 15       28 29 30 31          44 45 46 47          60 61 62 63
```

É a mesma ordem (x mais rápido, depois z, depois y) em que o `geolyzer.scan`
devolve os 64 valores no OC (`xzy`): `data[i+1]` do scan é o bloco `i` da
seção, sem conversão. Se a calibração achar outra ordem no Rebooted, uma tabela
de tradução de 64 posições resolve.

#### Campos

| Campo | Codificação | Tamanho | Significado | Origem |
|---|---|---|---|---|
| `known` | 1 bit/bloco (int64) | 8 B | bloco já observado | qualquer scan |
| `air` | 1 bit/bloco (int64) | 8 B | é ar | scan (ar lê 0) ou bloco quebrado |
| `fluid` | 1 bit/bloco (int64) | 8 B | água/lava (≈ 100) | scan ou `detect()` |
| `bedrock` | 1 bit/bloco (int64) | 8 B | bedrock (-1) | scan |
| `exact` | 1 bit/bloco (int64) | 8 B | informação certa, não estimada | `detect()`, `analyze()`, bloco quebrado |
| `iv` | 2 × i16 por bloco (string) | 256 B (0 se tudo zero) | intervalo de dureza `[lo, hi]` × 10 | interseção das leituras |
| `names` | esparsa | ~0–15 B | nome do bloco (id na paleta do mundo) | `analyze()` |
| `seen` | u32 | 4 B | último scan de precisão | agendador |
| `watched` | u32 | 4 B | última vigia (ar ↔ sólido) | agendador |
| `changedAt` | u32 | 4 B | última mudança detectada | detecção de mudança |
| versão | u8 | 1 B | versão do formato + flag "tem `iv`" | — |
| **total** | | **54 B a ~310 B** | **~1 a 5 B por bloco** | |

#### Máscaras (1 bit por bloco)

Cada pergunta de sim/não sobre os 64 blocos é **um inteiro de 64 bits**: o
bit `i` responde pelo bloco `i`.

```lua
local bit = 1 << i
m = m | bit                  -- liga o bit i
m = m & ~bit                 -- desliga o bit i
if m & bit ~= 0 then ... end -- testa o bit i
```

Exemplo: camada de cima inteira de ar (bits 48..63) → `air = 0xFFFF000000000000`.

Detecção de mudança ar ↔ sólido dos 64 blocos de uma vez:

```lua
local novoAr = 0
for i = 0, 63 do
  if data[i + 1] == 0 then novoAr = novoAr | (1 << i) end
end
local mudou = (novoAr ~ sec.air) & sec.known   -- "~" binário = XOR no Lua 5.3
```

Estado de um bloco pela combinação das máscaras:

```
known=0              → desconhecido
air=1                → ar
fluid=1              → líquido
bedrock=1            → bedrock
nenhuma das três     → sólido: dureza em iv[i]
```

Invariantes: `air`, `fluid` e `bedrock` são mutuamente exclusivos e contidos
em `known`; `exact` está contido em `known`.

#### Intervalos de dureza (4 bytes por bloco)

```
lo = floor(dureza_mínima × 10)     ex.: 2,87 → 28
hi = ceil (dureza_máxima × 10)     ex.: 3,12 → 32     → entre 2,8 e 3,2
```

- **Com sinal (i16):** de -3276,8 a 3276,7. Leituras com ruído podem ficar
  negativas (perto da bedrock, -1). Valores fora da faixa são alargados até o
  limite, nunca estreitados.
- **Tolerância de ponto flutuante:** `floor(h×10 + 10⁻⁶)` e
  `ceil(h×10 − 10⁻⁶)`, para que um resultado de conta como
  `0.1 + 0.2 = 0.30000000000000004` vire `[0,3; 0,3]` e não `[0,3; 0,4]`.

- **Arredondamento conservador:** `lo` para baixo, `hi` para cima — a
  quantização nunca estreita o intervalo além do que as leituras provam.
- String de 256 bytes; bloco `i` nos bytes `4i+1 .. 4i+4`:

  ```
  iv = [lo₀ hi₀][lo₁ hi₁] ... [lo₆₃ hi₆₃]
  ```
  ```lua
  local lo, hi = string.unpack("<i2i2", sec.iv, 4 * i + 1)
  ```
- **String e não tabela:** 256 B contra ~1 KB de uma tabela Lua de 64
  números. Como um scan atualiza os 64 blocos juntos, a string é
  desempacotada, atualizada e reempacotada uma única vez por scan.
- Para ar, líquido e bedrock o intervalo não é usado (fica zerado).
- **Seção sem nenhum intervalo** (só ar, líquido ou desconhecido) guarda
  `iv = nil` e não gasta os 256 bytes, nem em RAM nem no disco.

#### Nomes (só blocos analisados)

`analyze()` só alcança o bloco vizinho, então poucos blocos têm nome. Lista
esparsa `{ [45] = 3 }` = "bloco 45 é o nome nº 3 da paleta". No disco: 1 byte
de contagem + 3 bytes por bloco (`u8 i`, `u16 id`). Quando há nome, ele
**vence** o intervalo.

A **paleta é do mundo inteiro**, não da região: há poucos nomes distintos
(algumas dezenas), e assim o store não precisa entender nomes. Ela fica num
arquivo próprio, gerenciado pelo `world`.

#### Tempos

`seen`, `watched` e `changedAt` usam o **relógio próprio do geoserver**
(segundos de funcionamento acumulados, salvos em disco). `os.time()` não
serve: segue a hora do jogo, que pula com `/time set` ou quando todos dormem.

#### Codificação em bytes

```
u8   versão (4 bits baixos) + flag 0x10 = tem iv
i64  known, air, fluid, bedrock, exact
u32  seen, watched, changedAt
256 bytes de iv                       (só com a flag)
u8   n, depois n × (u8 bloco, u16 id)  nomes, em ordem de bloco
```

#### API (`geosense/section.lua`, implementada)

```lua
section.new()                              --> seção vazia
section.state(sec, i)                      --> "unknown"|"air"|"fluid"|"bedrock"|"solid"
section.setState(sec, i, estado, lo, hi, exato)
    -- mantém as invariantes; mudar de estado (ou virar ar) apaga o nome
section.isExact(sec, i)
section.interval(sec, i)                   --> lo, hi (dureza)
section.ivUnpack(sec) / section.ivPack(sec, t)
    -- os 128 limites quantizados de uma vez: um scan reempacota uma só vez
section.name(sec, i) / section.setName(sec, i, id | nil)
section.qlo(h) / section.qhi(h) / section.dq(q)   -- quantização
section.validate(sec)                      --> true | false, motivo
section.encode(sec) / section.decode(bytes)
section.countWide(sec, largura)            --> nº de sólidos incertos
section.codec{wide = 0.5}                  --> codec para o store (5.7)
```

### 5.5 Formato da região (arquivo)

A região (4×4×4 seções = 16³ blocos, ~20 KB) é a unidade de leitura, gravação
e cache. O OC só abre arquivos em `r`, `w` ou `a` — não há leitura+escrita,
então não dá para alterar um trecho no meio do arquivo: a região é sempre
lida e gravada inteira.

Arquivo `regions/r.<rx>.<ry>.<rz>.dat`:

```
"GSR1"           identificador + versão do formato
i64  present     bit j = seção j da região existe
u8   nCampos     resumo: para cada campo, nome (u8 tamanho + bytes) + valor i64
para cada bit ligado de present, em ordem:  u16 tamanho + bytes da seção
u32  checksum    Adler-32 de tudo que vem antes
```

Resumo da região (sempre em RAM, mesmo com a região no disco). Os campos são
definidos pelo codec da seção (ver 5.7); o store só acrescenta `sections`.
Valores sempre inteiros. Campos do codec da seção (`section.codec{wide = 0.5}`):

| Campo | O que é |
|---|---|
| `sections` | quantas seções conhecidas |
| `wide` | blocos sólidos com intervalo mais largo que `wide` (incerteza genérica, não "talvez minério") |
| `known` | blocos observados (soma) |
| `oldestSeen` | scan de precisão mais antigo (mínimo; 0 = alguma seção nunca) |
| `oldestWatched` | vigia mais antiga (mínimo) |
| `lastChange` | mudança mais recente (máximo) |

Com o resumo, o agendador sabe onde vale a pena olhar sem carregar o mapa
inteiro e sem a lib saber o que é minério.

### 5.6 O que **não** é gravado

| Não gravado | Motivo |
|---|---|
| Leituras individuais | com ruído uniforme, `[lo, hi]` resume tudo que as leituras dizem |
| "É minério?" | depende do perfil de camada; é do miner (`ores.lua`), calculado na hora |
| Veios | derivados; recalculados quando o servidor inicia |
| Reservas de robôs, blocos protegidos | não descrevem o mundo; ficam em `jobs` e `nav` |

### 5.7 Interface do store (implementada)

```lua
store:get(skey)           --> seção | nil
  -- nil = nunca guardada. Devolve A cópia (não um clone): quem altera
  -- deve chamar put depois.
store:put(skey, sec)      -- insere/atualiza; marca a região como suja
store:has(skey)           --> boolean (nunca carrega nada)
store:remove(skey)        --> boolean (existia?)
store:each(area, fn)      -- fn(skey, sec) para cada seção na área de blocos
                          -- {x1, y1, z1, x2, y2, z2} (inclusiva)
store:summary(rkey)       --> resumo da região (somente leitura) | nil
store:eachRegion(fn)      -- fn(rkey, resumo) para toda região conhecida
store:flush()             --> nº de regiões gravadas ou apagadas
store:close()             -- flush + libera a RAM
store:stats()             --> {regions, known, sections, hits, misses,
                          --   reads, writes, evictions}
```

O store não interpreta a seção. Ele recebe um **codec**:

```lua
codec.encode(sec) -> string
codec.decode(string) -> sec
codec.contrib(sec) -> { campo = inteiro, ... }            -- opcional
codec.fields = { {"wide", "sum"}, {"oldestSeen", "min"} } -- opcional
```

O resumo de uma região combina o `contrib` das suas seções com `sum`, `min`
ou `max`, e o store sempre acrescenta `sections`. O codec real é o
`section.codec()` (5.4); os testes do store usam um codec simples.

Arquivos:

```
src/lib/geosense/store/
  keys.lua        chaves e índices 0..63 (funções puras)
  lru.lua         ordem de uso (lista duplamente ligada, O(1))
  base.lua        núcleo: regiões em RAM, LRU, índice, resumos, get/put/...
  memory.lua      MemoryStore — sem disco (região descartada é esquecida)
  regionfile.lua  RegionFile  — formato do arquivo, gravação atômica, recuperação
  fs.lua          adaptador do sistema de arquivos do OpenOS
  disk.lua        DiskStore   — núcleo + RegionFile (cache LRU de regiões)
```

| Quem | Usa |
|---|---|
| Servidor | `DiskStore.new{dir = "/var/geoserver/regions", codec = ...}` |
| Robô | `MemoryStore.new{codec = ..., maxRegions = 8}` |
| Testes | `MemoryStore` sem limite, `DiskStore` com sistema de arquivos falso |
| Futuro (banco num Server próprio) | um backend remoto com a mesma interface do `RegionFile` |

Opções comuns: `maxRegions`, `minFree` + `freeMemory` (limite pela memória
livre real), `log(nível, fmt, ...)`, `onEvict(rkey, esquecida)`.

### 5.8 Algoritmos do store

Estado em RAM:

```lua
index   = {}  -- rkey -> {present = int64, summary = tabela, onDisk = bool}
              --   TODA região conhecida, em RAM ou só no disco
regions = {}  -- rkey -> {secs = {[j] = seção}, dirty, sumDirty}
              --   só as regiões carregadas
lru     = ... -- ordem de uso das regiões carregadas
```

Ao abrir, o `DiskStore` lista o diretório e lê só o **cabeçalho** de cada
arquivo (primeiros 1024 bytes) para montar o `index`.

**`get(skey)`**

```
rk, j = regionOf(skey)
se o bit j de index[rk].present está desligado: devolve nil   -- sem tocar no disco
r = regions[rk]
se não está em RAM: lê o arquivo inteiro e decodifica as seções
lru.paraFrente(rk); liberarMemóriaSePreciso()
devolve r.secs[j]
```

- O `index` faz o papel do **cache negativo**: uma seção ou região ausente
  nunca causa leitura de arquivo.
- A decodificação é **imediata** (todas as seções da região), porque o resumo
  precisa delas e um scan costuma usar as seções vizinhas logo em seguida.

**`put(skey, sec)`**

```
rk, j = regionOf(skey)
se a região existe (RAM ou disco): carrega como no get   -- para regravar o arquivo inteiro
senão: cria região vazia em RAM
r.secs[j] = sec; index[rk].present |= (1 << j)
r.dirty = true; r.sumDirty = true
lru.paraFrente(rk); liberarMemóriaSePreciso()
```

- **Gravação adiada:** `put` não toca no disco.
- `put` **sempre reinsere** o objeto: se a região foi descartada entre o `get`
  e o `put`, ela é recarregada e a seção reinserida; nada se perde.
- **Resumo preguiçoso:** `put` só marca `sumDirty`. O resumo é recalculado
  (O(64)) quando alguém pede (`summary`) ou quando a região é gravada. Isso
  trata `min`/`max` corretamente, o que uma atualização "pela diferença" não
  conseguiria.

**`liberarMemóriaSePreciso()`**

```
enquanto há mais de 1 região em RAM e
      (regiões > maxRegions  ou  freeMemory() < minFree):
    rk = lru.maisAntiga()             (nunca a região em uso)
    DiskStore:  se suja, grava; se a gravação falhar, PARA (fica em RAM)
    MemoryStore: esquece a região (sai também do index)
    tira da RAM; onEvict(rk, esquecida)
```

Se o disco encher, a região fica em RAM acima do limite: é melhor estourar a
memória temporariamente do que perder conhecimento.

**`flush()`**: grava toda região suja; região que ficou sem seções tem o
arquivo apagado. O geoserver chama a cada X segundos e ao desligar.

### 5.9 Gravação segura e recuperação (`RegionFile`)

**`write`**:

```
1. grava tudo em  r.X.Y.Z.tmp
2. apaga          r.X.Y.Z.dat
3. renomeia       .tmp → .dat
```

**Ao abrir** (`scan`):

| Encontrado | Significa | Ação |
|---|---|---|
| `.tmp` e `.dat` | queda durante o passo 1 | apaga o `.tmp` (vale a versão antiga) |
| só `.tmp` | queda entre os passos 2 e 3 | renomeia para `.dat` (vale a versão nova) |
| cabeçalho inválido | arquivo danificado | renomeia para `.bad` |

**`read`**: confere o checksum do arquivo inteiro. Se não bater, o arquivo vai
para `.bad`, a região é esquecida e será escaneada de novo. Um `.tmp`
incompleto de uma região nova cai nesse caso.

Na pior das hipóteses perde-se **uma região**, nunca o mapa inteiro.

### 5.10 Custos

| Operação | Região em RAM | Região só no disco | Seção/região ausente |
|---|---|---|---|
| `get` | O(1) | 1 leitura (≤ ~20 KB) | O(1), sem disco |
| `put` | O(1) | 1 leitura (≤ ~20 KB) | O(1) |
| `has` | O(1) | O(1) | O(1) |
| `summary` | O(64) se mudou, senão O(1) | O(1) | O(1) |
| descarte | 1 gravação se suja | — | — |
| `flush` | 1 gravação por região suja | — | — |

### 5.11 Testes do store

`lua5.3 tests/run.lua` (Lua puro, fora do jogo). Cobrem:

- chaves, índices e regiões com coordenadas negativas;
- formato do arquivo, checksum, arquivo cortado;
- descarte, recarga, limite pela memória livre;
- quedas de energia simuladas em cada passo da gravação, arquivo corrompido,
  disco cheio;
- um teste com **arquivos de verdade** no disco;
- comparação aleatória (milhares de operações) contra uma tabela simples,
  com descarte e reaberturas.

Os testes foram conferidos com defeitos introduzidos de propósito (descarte
sem gravar, resumo desatualizado, `min` trocado por `max`, recuperação errada,
`has` e `each` sem filtro): todos foram detectados.

O adaptador `fs.lua` do OpenOS **ainda não foi testado no jogo**: os testes
usam um sistema de arquivos falso e um de Linux.

### 5.12 Outras "tabelas" do banco

| Tabela | Persistida? | Por quê |
|---|---|---|
| blocos (`world`) | sim, HD | é o conhecimento caro de obter |
| veios (`veins`) | não | derivada; recalculada a partir dos blocos ao iniciar |
| robôs e reservas (`jobs`) | sim, arquivo pequeno | evita entregar o mesmo veio a dois robôs depois de reiniciar |

### 5.13 Garantias

- **Um único gravador:** só o servidor grava, e o laço de eventos processa uma
  mensagem por vez → cada atualização é atômica, sem travas.
- Robôs nunca gravam direto: mandam observações e o servidor decide.
- Serviços dentro do servidor acessam o banco por chamada de função (sem
  rede), porque o agendador faz acessos demais.

## 6. Algoritmos

### 6.1 A API do geolyzer

- `geolyzer.scan(x, z, y, w, d, h)` → durezas de uma caixa relativa ao
  geolyzer, **no máximo 64 blocos por chamada**, alcance ~32.
- `geolyzer.analyze(lado)` → nome, dureza, ferramenta do bloco **adjacente**
  (exato).
- `geolyzer.detect(lado)` → sólido/ar/líquido do bloco adjacente.

### 6.2 Modelo de leitura por intervalos

No OC o ruído é **uniforme e limitado**:
`leitura = dureza + u × distância × ruído / 33`, com `u ∈ [-1, 1)`.

```
leitura r de um observador a distância d  →  a = 1,05 × ruído × d / 33
intervalo da leitura: [r - a, r + a]
conhecimento do bloco: [lo, hi] = interseção de todas as leituras
```

- **Converge rápido:** a largura cai ~1/n (a média cai só ~1/√n).
- **Vários observadores** se somam naturalmente; uma leitura de perto
  estreita o intervalo de uma vez.
- **Mudança:** se o intervalo novo **não cruza** `[lo, hi]`, o bloco mudou →
  zera, recomeça do intervalo novo e dispara `changed`.
- **Ar lê exatamente 0**: ar ↔ sólido é detectado com 1 leitura, a qualquer
  distância.
- **Leituras exatas** (`detect`/`analyze`, "eu quebrei esse bloco") substituem
  tudo.
- Se a calibração mostrar que o ruído não é uniforme, troca-se a função de
  intervalo por média ± margem; o resto da lib não muda.

### 6.3 Seção e região

Formato da seção (máscaras de 1 bit por bloco, intervalos, nomes, tempos)
e da região: ver **5.3 a 5.5**.

### 6.4 Valores de dureza (vanilla 1.21)

| Bloco | Dureza |
|---|---|
| Ar | 0 |
| Terra, netherrack | 0,4–0,6 |
| Pedra, granito, tufo | 1,5 |
| Minérios comuns | 3,0 |
| Deepslate | 3,0 |
| Minérios em deepslate | 4,5 |
| Ancient debris | 30 |
| Obsidiana | 50 |
| Água/lava | 100 |
| Bedrock | -1 |

### 6.5 Classificação (`geominer/ores.lua`)

O `geosense` entrega `[lo, hi]`; o `ores.lua` classifica pelo perfil da camada
(Y absoluto):

- **minério:** `[lo, hi]` inteiro dentro de uma faixa de minério;
- **rocha:** `[lo, hi]` não cruza nenhuma faixa de minério;
- **talvez:** o resto → prioridade no agendador; se continuar ambíguo, o robô
  confirma com `analyze()`.

| Faixa de Y | Rocha base | Minério | Regra |
|---|---|---|---|
| Y > 8 | pedra 1,5 | 3,0 | ≈ 3,0 → minério |
| Y < 0 | deepslate 3,0 | 4,5 | ≈ 4,5 → minério |
| 0 a 8 | misto | 3,0 / 4,5 | ambíguo: evitar por padrão ou confirmar com `analyze()` |

### 6.6 Agendador do servidor

Escolhe continuamente o par **(geolyzer, seção)** de maior pontuação:

```
pontuação = pedido           × P_PEDIDO          (um robô pediu essa área)
          + incerteza        × ganho(distância)  (blocos "talvez" que um scan dali estreitaria)
          + idade/TTL        × P_VIGIA           (há quanto tempo ninguém olha)
          + perto_de_mudança × P_MUDANÇA         (mudou algo do lado)
```

- **Vigia:** varredura de 1 leitura que percorre todas as seções em ciclo,
  só para pegar ar ↔ sólido.
- **Ganho** considera a distância: usa o geolyzer mais próximo da seção.
- **Orçamento:** N scans por segundo; pausa se a energia do servidor baixar.

### 6.7 Veios (`geoserver/veins.lua`)

- Blocos "minério"/"talvez" vizinhos (6 direções) agrupados com union-find,
  atualizado aos poucos: quando um bloco muda, só o veio dele é recalculado.
- Cada veio: blocos, centro, valor (`minérios + 0,5 × talvez`), estado
  (`livre`/`reservado`/`esgotado`).

### 6.8 Jobs e reservas (`geoserver/jobs.lua`)

```
robô → job.req {pos, energia, slotsLivres}
servidor escolhe o veio livre com maior  valor / (custo de viagem + custo de cavar)
         respeitando o alcance pela energia informada
servidor → job {veioId, blocos, prazo = 5 min}
robô renova o prazo com heartbeat; se sumir, o veio volta a ficar livre
```

- Um veio nunca vai para 2 robôs ao mesmo tempo.
- Cada bloco quebrado é reportado (ar exato) e propagado para os outros.

### 6.9 Execução no robô (`geominer/worker.lua`)

1. Pede um job.
2. Planeja a rota com **A\*** sobre o cache local (preenchido pela área que o
   servidor manda). Custos:
   - ar: 1;
   - sólido: 1 + custo de cavar pela dureza;
   - líquido, bedrock, bloco protegido: **proibido**;
   - desconhecido: custo alto.
3. Anda. Em cada passo:
   - verificações de segurança (energia, ferramenta, inventário);
   - processa as mensagens que chegaram;
   - esbarrou em outro robô (`entity`) → espera e desvia.
4. No veio: `analyze()` antes de quebrar cada bloco; se não for minério,
   reporta ao servidor.
5. Escaneia com o próprio geolyzer pelo caminho (leituras de perto são as
   mais valiosas).
6. Inventário cheio ou energia baixa: volta para a base, descarrega, pede
   outro job.

### 6.10 Modo offline

Sem servidor (ou sem modem), o robô usa um `world` local com `MemoryStore`:
estações em grade a cada ~16 blocos, scan da vizinhança, classificação,
veios e coleta, tudo localmente.

## 7. Concorrência

### Servidor — laço de eventos único

```
loop:
  processar TODAS as mensagens pendentes (event.pull com timeout 0)
  fazer K scans do agendador (cada um leva ~1 tick)
  a cada X s: db.flush(), atualizar a tela
```

A fila de sinais do OC é limitada (~256): esvaziar com frequência e manter K
pequeno quando houver muitos robôs.

### Robô

Mensagens lidas entre os passos (gancho no `nav`). Ler a posição e chamar
`scan` em seguida é atômico (a thread só troca em `event.pull`/`os.sleep`).

## 8. Protocolo (`geonet`)

- Porta 4200. Mensagem = `(tipo, seq, payload)`, payload binário em
  `string.pack`.
- Pacote do modem ≤ ~8 KB → fragmentação quando preciso. Um scan de 64 blocos
  ≈ 140 bytes.
- ACK e retransmissão para mensagens importantes (`job`, `exact`).

| Mensagem | Direção | Conteúdo |
|---|---|---|
| `hello` / `welcome` | R→S / S→R | id, upgrades, base absoluta / calibração, config |
| `obs` | R→S | posição do observador, caixa, 64 leituras empacotadas |
| `exact` | R→S | posição, tipo (ar/sólido/líquido), nome/dureza do `analyze` |
| `area.req` / `area` | R→S / S→R | pedido de seções em volta / seções empacotadas |
| `changed` | S→R | seções que mudaram na área assinada |
| `job.req` / `job` / `job.done` / `job.abort` | ambos | ciclo de trabalho |
| `hb` | R→S | posição, energia, estado (renova a reserva) |

## 9. Fases

| Fase | Entrega | Como testar |
|---|---|---|
| ~~0~~ | ~~Arrumar o robô antigo~~ — substituída: o código antigo foi para `legacy/` e o projeto recomeça de baixo para cima, pelo store | — |
| **1** | `geosense`: **store ✅**, **seção ✅**, depois intervalos, `world`, sensor, calibração | simulador com ruído uniforme: convergência, detecção de mudança, memória, persistência |
| **2** | `geoserver` sozinho com os próprios geolyzers: `db`, agendador, tela, `geoserver sensors` | servidor simulado mapeando minérios em volta, sem robôs |
| **3** | `geonet` + cliente no robô: observações, área, mudanças | simulador com várias máquinas e modem falso |
| **4** | `ores`, veios, jobs e `worker` com 1 robô + modo offline | robô simulado minerando veios atribuídos |
| **5** | Vários robôs: reservas, heartbeat, colisões, nó sensor | 3 robôs simulados no mesmo mundo |
| **6** | Instalador, README e guia de montagem | — |

Cada fase vira um commit testado. As fases 1 e 2 já entregam algo útil no
jogo: um servidor que mapeia os minérios em volta.

## 10. Testes e simulador

Os testes rodam em Lua puro, fora do jogo:

```bash
lua5.3 tests/run.lua          # todos
lua5.3 tests/run.lua disco    # só os que têm "disco" no nome
```

Já existe:

- `tests/t.lua` — mini framework de testes;
- `tests/fakefs.lua` — sistema de arquivos em memória com simulação de queda
  de energia e disco cheio;
- `tests/posixfs.lua` — sistema de arquivos de verdade (Linux).

Para as próximas fases, o simulador antigo (`legacy/sim/mock.lua`, que imita
as APIs do OpenComputers) será reaproveitado e estendido com:

- geolyzer com ruído uniforme pela distância (como no OC);
- bloco Geolyzer (posição fixa) para o servidor;
- **várias máquinas** no mesmo mundo, com modem falso entre elas.

## 11. A confirmar no jogo

O simulador testa a lógica, não o mod. Confirmar no Rebooted:

- se o ruído é mesmo **uniforme** e se o ar lê **exatamente 0**
  (`calibrate` mede);
- a **ordem dos índices** do `scan` e o alcance máximo;
- custo de energia de um scan (bloco e upgrade);
- tamanho máximo de pacote e tamanho da fila de sinais na config;
- se o Chunkloader Upgrade funciona dentro de um Server;
- custos de energia por movimento e textos exatos dos erros do robô.
