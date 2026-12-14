# geominer

Mineração com geolyzer para **OpenComputers: Rebooted** (Minecraft 1.21.1),
em Lua / OpenOS.

Um **servidor central no jogo** mantém o conhecimento do mundo, escaneando
continuamente com seus próprios geolyzers, e distribui veios de minério para
vários **robôs**. A percepção do ambiente fica numa lib independente,
`geosense`, reaproveitável em outros projetos.

O plano completo (arquitetura, formatos, algoritmos e fases) está em
[`docs/PLANO.md`](docs/PLANO.md).

## Estado

| Parte | Estado |
|---|---|
| `geosense/store`: armazenamento do conhecimento de mundo (RAM e disco) | ✅ implementado e testado fora do jogo |
| `geosense/section`: os 64 blocos de uma seção (máscaras, intervalos, nomes) | ✅ implementado e testado fora do jogo |
| `geosense/interval`: regra de observação (ruído, interseção, mudanças) | ✅ implementado e testado fora do jogo |
| `geosense`: `world`, sensor, calibração | ⏳ próxima etapa |
| `geoserver`, `geonet`, robôs | ⏳ |

No jogo, por enquanto, dá para instalar a lib e rodar o autoteste
(`geosense-selftest`); o servidor e os robôs vêm nas próximas fases.

## Instalação no jogo (OPPM)

Precisa de um computador com **OpenOS**, **Internet Card** e a **CPU em
Lua 5.3** (com a CPU na mão: shift + clique direito para trocar).

1. Registre o pacote no OPPM (uma vez só):

   ```
   wget -f https://raw.githubusercontent.com/HiperDev42/GeoSense/main/oppm/setup.lua /tmp/geosense-setup.lua
   /tmp/geosense-setup.lua
   ```

   O script acrescenta a definição do pacote ao `/etc/oppm.cfg`, mantendo o
   que já existia, e guarda a versão anterior em `/etc/oppm.cfg.bak`.

2. Instale e teste:

   ```
   oppm install geosense
   geosense-selftest
   ```

3. Para receber as atualizações do GitHub:

   ```
   oppm update geosense
   ```

Os arquivos vão para `/usr/lib/geosense/` e `/usr/bin/geosense-selftest.lua`.

Detalhes:

- O pacote é definido no `/etc/oppm.cfg` porque o OPPM só lê `programs.cfg`
  da lista central do OpenPrograms na branch `master`, e este repositório
  usa `main`. A definição oficial fica em [`programs.cfg`](programs.cfg);
  rode o `setup.lua` de novo se ela mudar.
- A pasta da lib é instalada inteira (`:main/src/lib/geosense`): arquivos
  novos chegam com `oppm update` sem mexer na configuração. Para isso o OPPM
  consulta a API do GitHub, que aceita 60 consultas por hora por IP sem
  login (cada instalação ou atualização usa 2).
- O GitHub pode levar alguns minutos para servir um arquivo recém-enviado:
  se uma atualização não aparecer, espere e rode `oppm update` de novo.

## Estrutura

```
src/lib/geosense/store/   armazenamento por regiões (ver docs/PLANO.md, seção 5)
src/lib/geosense/section.lua  formato de uma seção de 64 blocos (seção 5.4)
src/lib/geosense/interval.lua regra de observação (seção 6.2)
src/bin/geosense-selftest.lua autoteste para rodar no jogo
programs.cfg              definição do pacote OPPM
oppm/setup.lua            registra o pacote no /etc/oppm.cfg
tests/                    testes em Lua puro
docs/PLANO.md             plano do projeto
legacy/                   código do desenho antigo (robô sozinho), para reaproveitar
```

## Testes

Precisa de Lua 5.3:

```bash
lua5.3 tests/run.lua
```

Para rodar só alguns testes, passe um trecho do nome:

```bash
lua5.3 tests/run.lua disco
```

## `legacy/`

Código da primeira versão, quando o robô trabalhava sozinho: detecção de
upgrades, navegação segura, volta para a base, calibração do geolyzer e um
simulador das APIs do OpenComputers. Ele não é mais mantido (os testes dele
estão quebrados), mas partes serão reaproveitadas nas próximas fases.
