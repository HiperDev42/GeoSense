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

Ainda não há nada para rodar no jogo.

## Estrutura

```
src/lib/geosense/store/   armazenamento por regiões (ver docs/PLANO.md, seção 5)
src/lib/geosense/section.lua  formato de uma seção de 64 blocos (seção 5.4)
src/lib/geosense/interval.lua regra de observação (seção 6.2)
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
