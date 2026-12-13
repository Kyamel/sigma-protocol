# Como rodar e testar o Sigma Protocol

Guia completo para compilar, executar e testar o protocolo de transferência
confiável de arquivos sobre UDP. Cobre desde o básico (subir servidor e cliente)
até os experimentos de desempenho, a mini-CDN, o dashboard, as capturas no
Wireshark e a suíte de testes automatizados.

Documentos relacionados: [especificação do protocolo](protocolo.md) ·
[fluxo da aplicação](aplicacao.md) · [dashboard web](dashboard.md) ·
[deploy na nuvem](../deploy/gcp/README.md) · [experimentos](experimentos/README.md).

---

## 0. Atalhos com `make`

Há um `Makefile` na raiz que encapsula os comandos abaixo. Veja todos com
`make help`. Os principais:

| Comando | O que faz |
| --- | --- |
| `make init` | compila, cria o arquivo de teste e sobe o servidor (com dashboard) |
| `make server` | sobe um servidor (foreground) |
| `make list` | lista os arquivos do servidor |
| `make downloadFile FILE=x` | baixa um arquivo (`get`) |
| `make sendFile SRC=caminho` | envia um arquivo (`put`) |
| `make probe` / `make mini-cdn` | seleção por RTT / 2 servidores locais + probe |
| `make cloud-probe` / `make cloud-download` | compara/baixa do servidor na nuvem |
| `make scenario1..4` / `make perf` | cenários de desempenho (CSV em `results/`) |
| `make window-compare` | stop-and-wait (janela 1) vs. janela deslizante (1024) |
| `make test` / `vet` / `lint` / `race` / `fuzz` | testes automatizados |
| `make report` | compila o relatório |

Qualquer parâmetro é sobrescrevível, ex.: `make downloadFile FILE=foto.png
SERVER=1.2.3.4:9000`. As seções abaixo detalham os comandos equivalentes.

---

## 1. Pré-requisitos e build

O `go` vem do ambiente Nix (não está no PATH por padrão).

```sh
# abre o shell de desenvolvimento (go, tc, wireshark-cli, latex, etc.)
nix develop path:.

# ou rode comandos avulsos sem entrar no shell:
nix develop path:. -c <comando>
```

Compilar os binários:

```sh
nix develop path:. -c go build -o bin/ ./cmd/...
# gera bin/sigma-server e bin/sigma-client
```

Criar um arquivo de teste (os experimentos pedem ≥ 80 MB; fica fora do Git):

```sh
mkdir -p shared
head -c 83886080 /dev/urandom > shared/teste.bin   # 80 MiB aleatório
```

---

## 2. Conceitos de uso

- **A senha vem da variável `SIGMA_PASSWORD`** (nunca de flag, para não vazar em
  `ps`/histórico). No servidor é obrigatória; no cliente, se não estiver no
  ambiente, é pedida no terminal.
- **As flags vêm *antes* do comando** no cliente (`sigma-client [flags] COMANDO`).
- Use `-h` em cada binário para ver todas as flags.

### Flags do servidor (`sigma-server`)

| Flag | Padrão | Função |
| --- | --- | --- |
| `-bind` | `127.0.0.1:9000` | endereço UDP. Use `:9000` para todas as interfaces (acesso remoto) |
| `-dir` | `./shared` | diretório compartilhado (downloads leem daqui; uploads gravam aqui) |
| `-window` | `32` | janela de transmissão em blocos |
| `-rto` | `1s` | timeout de retransmissão inicial |
| `-dashboard` | (vazio) | endereço HTTP do dashboard (ex.: `:8080`) |
| `-sim-loss` | `0` | simula perda: prob. de descartar cada datagrama enviado (0–1) |
| `-sim-delay` | `0` | simula atraso adicionado a cada datagrama enviado |
| `-v` | `false` | log detalhado |

### Flags e comandos do cliente (`sigma-client`)

Comandos: `probe` (mede RTT e escolhe), `list`, `get NOME`, `put CAMINHO`.

| Flag | Padrão | Função |
| --- | --- | --- |
| `-servers` | `127.0.0.1:9000` | servidores separados por vírgula (mini-CDN) |
| `-server` | (vazio) | força um servidor, sem medir RTT |
| `-o` | `.` | diretório de destino dos downloads |
| `-window` | `32` | janela de transmissão em blocos |
| `-rto` | `1s` | timeout de retransmissão inicial |
| `-pings` | `5` | PINGs por servidor na seleção |
| `-csv` | (vazio) | acrescenta uma linha de métricas da transferência a este CSV |
| `-sim-loss` / `-sim-delay` | `0` | simulação de perda/atraso |

---

## 3. Teste básico (um servidor, loopback)

Terminal 1 — servidor:

```sh
export SIGMA_PASSWORD=segredo
nix develop path:. -c bin/sigma-server -bind 127.0.0.1:9000 -dir shared -v
```

Terminal 2 — cliente:

```sh
export SIGMA_PASSWORD=segredo
C="nix develop path:. -c bin/sigma-client -server 127.0.0.1:9000"

$C list                         # lista os arquivos do servidor
$C -o downloads get teste.bin   # baixa; imprime sha256 original e recebido
$C put caminho/arquivo.ext      # envia um arquivo para o servidor
```

O que observar no **download/upload**:

- `sha256 original` e `sha256 recebido` — devem ser **iguais** (integridade).
- `goodput` (Mbit/s), `duração`, `DATA recebidos/enviados`, `duplicados`,
  `corrompidos`, `RTT` e `retransmissões`.
- Mensagem final `integridade: OK (hashes iguais)`.

---

## 4. Autenticação e tratamento de erros

Como provocar e verificar cada caso:

| Teste | Como provocar | Resultado esperado |
| --- | --- | --- |
| Senha incorreta | `SIGMA_PASSWORD=errada ... list` | `erro: senha incorreta` (ERROR `AUTH_FAILED`) |
| Arquivo inexistente | `... get naoexiste.bin` | `erro: arquivo não encontrado no servidor` (`NOT_FOUND`) |
| Upload de nome já existente | `... put arquivo-que-ja-existe` | `já existe um arquivo com esse nome` (`EXISTS`) |
| Destino local já tem o arquivo | `get` 2× no mesmo `-o` | `já existe um arquivo com esse nome no destino local` |
| Dados corrompidos | perda/corrupção na rede (ver §6) | datagramas rejeitados por CRC32C são **descartados e recontados**; a transferência se recupera por retransmissão |
| Hash divergente | adulterar o arquivo durante um upload | servidor responde `HASH_MISMATCH` e descarta o temporário |
| Servidor fora do ar | parar o servidor e rodar o cliente | `servidor não responde` após as retransmissões |

A integridade é sempre verificada: o receptor grava em arquivo temporário e só
publica (rename) depois que o SHA-256 recebido bate com o do META.

---

## 5. Integridade (SHA-256)

O relatório pede o hash original e o recebido. O cliente já os imprime; para
conferir manualmente:

```sh
sha256sum shared/teste.bin            # original (no servidor)
sha256sum downloads/teste.bin         # recebido (no cliente)
# devem ser idênticos
```

O servidor também registra o SHA-256 de cada arquivo no log ao iniciar
(“arquivo disponível … sha256=…”).

---

## 6. Simulação de rede e os 4 cenários de desempenho

As flags `-sim-loss`/`-sim-delay` aplicam perda e atraso **na própria aplicação**
(sem precisar de `tc netem`), em cada datagrama **enviado**. Para obter um RTT
nominal `R`, aplique `R/2` em **cada lado** (ida + volta); para perda nos dois
sentidos, aplique a perda nos dois lados.

> Alternativa no SO (Linux, mais realista): `sudo tc qdisc add dev <iface> root
> netem delay 50ms loss 5%` e `sudo tc qdisc del dev <iface> root` para remover.

Rode cada cenário com um arquivo de **80 MiB** e grave as métricas com `-csv`.
Servidor e cliente no mesmo PC (loopback), janela grande para a janela deslizante
aparecer:

| Cenário | RTT | Perda | Servidor | Cliente |
| --- | --- | --- | --- | --- |
| C1 | 25 ms | 0 % | `-sim-delay 12.5ms` | `-sim-delay 12.5ms` |
| C2 | 100 ms | 0 % | `-sim-delay 50ms` | `-sim-delay 50ms` |
| C3 | 100 ms | 5 % | `-sim-delay 50ms -sim-loss 0.05` | `-sim-delay 50ms -sim-loss 0.05` |
| C4 | 400 ms | 5 % | `-sim-delay 200ms -sim-loss 0.05` | `-sim-delay 200ms -sim-loss 0.05` |

Exemplo (cenário C3):

```sh
# terminal 1 (servidor)
export SIGMA_PASSWORD=segredo
nix develop path:. -c bin/sigma-server -bind 127.0.0.1:9000 -dir shared \
  -window 1024 -rto 200ms -sim-delay 50ms -sim-loss 0.05

# terminal 2 (cliente)
export SIGMA_PASSWORD=segredo
nix develop path:. -c bin/sigma-client -server 127.0.0.1:9000 -o downloads \
  -window 1024 -rto 200ms -sim-delay 50ms -sim-loss 0.05 \
  -csv docs/experimentos/c3.csv get teste.bin
```

Métricas a medir (pedidas pelo enunciado): **RTT, throughput, taxa de perda e
número de retransmissões**, variando RTT e perda. As colunas do `-csv` já trazem
`rtt_avg_ms`, `goodput_mbps`, `retransmissions`, `duplicates`, `corrupt`, etc.
Os gráficos e a consolidação ficam em [`docs/experimentos/`](experimentos/README.md).

> **Janela deslizante vs. Stop-and-Wait:** o Sigma usa **Selective Repeat**
> (janela deslizante com retransmissão seletiva). Compare o goodput com
> `-window 1` (equivale a stop-and-wait) e `-window 1024` no mesmo cenário para
> evidenciar o ganho de desempenho.

---

## 7. Mini-CDN (seleção automática de servidor por RTT)

O enunciado pede **duas instâncias do servidor em máquinas diferentes**; o
cliente mede o RTT de cada uma e escolhe a de menor atraso. Há duas formas de
testar.

### 7.1 Duas instâncias locais (rápido, para validar o mecanismo)

Como no mesmo PC o RTT é ~0 para as duas, atrase uma com `-sim-delay` para a
escolha ficar visível:

```sh
export SIGMA_PASSWORD=segredo
# servidor A (perto)
nix develop path:. -c bin/sigma-server -bind 127.0.0.1:9000 -dir shared &
# servidor B (longe: +80 ms de RTT)
nix develop path:. -c bin/sigma-server -bind 127.0.0.1:9001 -dir shared -sim-delay 40ms &

# cliente mede o RTT dos dois e escolhe (deve escolher o A)
nix develop path:. -c bin/sigma-client -servers 127.0.0.1:9000,127.0.0.1:9001 -pings 10 probe
```

### 7.2 Local + nuvem (máquinas diferentes de verdade — recomendado)

Basta **1 VM na nuvem**; a segunda instância roda no seu PC. O RTT local (~ms)
vs. nuvem (dezenas/centenas de ms) diferencia os servidores naturalmente. O
deploy automatizado para o Google Cloud (Always Free) está em
[`deploy/gcp/`](../deploy/gcp/README.md).

Com o servidor da nuvem no ar (ex.: `IP_NUVEM:9000`), suba um servidor local
servindo **o mesmo arquivo** e rode o cliente:

```sh
# servidor LOCAL com o mesmo arquivo da nuvem (gerado de forma determinística)
mkdir -p shared-cloud
openssl enc -aes-256-ctr -pass pass:sigma-rc2 -nosalt -in /dev/zero 2>/dev/null \
  | head -c 83886080 > shared-cloud/teste.bin
export SIGMA_PASSWORD=segredo
nix develop path:. -c bin/sigma-server -bind :9000 -dir shared-cloud -window 1024 -dashboard :8081 &

# seleção automática (deve escolher o local)
nix develop path:. -c bin/sigma-client -servers IP_NUVEM:9000,127.0.0.1:9000 -pings 10 probe

# impacto no desempenho: automático (local) vs. forçando a nuvem
nix develop path:. -c bin/sigma-client -servers IP_NUVEM:9000,127.0.0.1:9000 -o dl -window 1024 -csv docs/experimentos/cdn-auto.csv get teste.bin
nix develop path:. -c bin/sigma-client -server IP_NUVEM:9000 -o dl -window 1024 -csv docs/experimentos/cdn-lento.csv get teste.bin
```

Respostas que o relatório pede (seção 6): **qual servidor foi escolhido**
(o de menor RTT mediano no `probe`), **qual o impacto no desempenho** (compare
duração/goodput do download automático vs. forçado) e **relação com CDNs** (o
cliente escolhe o destino mais próximo por RTT medido ativamente, como uma CDN
direciona ao edge mais próximo; CDNs reais também usam DNS/anycast, carga,
capacidade e localização de conteúdo — ver [aplicacao.md](aplicacao.md)).

---

## 8. Dashboard web

Mostra ao vivo RTT, throughput, perdas, retransmissões e **janela atual**. Suba
com `-dashboard` no servidor (emissor no download → mostra as cinco métricas) ou
no cliente, e abra no navegador:

```sh
nix develop path:. -c bin/sigma-server -bind :9000 -dir shared -dashboard :8080
# abra http://localhost:8080  (ou http://IP:8080 de outra máquina) e rode um get
```

Detalhes e o que cada métrica significa por papel: [dashboard.md](dashboard.md).

---

## 9. Capturas no Wireshark (evidências do relatório)

Capture na interface usada (`lo` para loopback; `eth0`/`wlan0` ou a interface
pública em testes remotos). Filtro para ver só o Sigma:

```
udp.port == 9000
```

Para decodificar os campos do cabeçalho Sigma, carregue o dissector
[`docs/experimentos/sigma.lua`](experimentos/sigma.lua) no Wireshark
(*Analyze → Reload Lua Plugins*).

Evidências a capturar:

- **Seleção de servidor:** os `PING`/`PONG` indo às duas instâncias e, em
  seguida, o `GET`/`META` indo **apenas** à escolhida.
- **ACKs e retransmissões:** um `DATA`, seu `ACK`, e um `DATA` retransmitido.
  Use `-sim-loss 0.05` para garantir retransmissões na captura.

---

## 10. Testes automatizados

```sh
nix develop path:. -c go test ./...        # suíte completa
nix develop path:. -c go vet ./...         # análise estática do compilador
nix develop path:. -c staticcheck ./...    # linter adicional
# fuzz do decodificador de cabeçalho:
nix develop path:. -c go test -run='^$' -fuzz=FuzzDecode -fuzztime=60s ./internal/wire/
```

Testes com detector de corrida (precisa de cgo/gcc do ambiente Nix):

```sh
# se o caminho do projeto tiver espaços, limpe o NIX_LDFLAGS antes (ver README)
nix develop path:. -c go test -race ./...
```

Cobertura por pacote inclui: `wire` (codec + vetor dourado + fuzz), `transport`
(janela deslizante, RTO, perdas), `discovery` (seleção mini-CDN), `server`
(e2e), `files`, `auth`.

---

## 11. Checklist de evidências para o relatório

- [ ] Hash original e recebido iguais (download e upload) — §5
- [ ] 4 cenários com RTT/throughput/perda/retransmissões, arquivo ≥ 80 MB — §6
- [ ] Gráficos dos resultados — [experimentos](experimentos/README.md)
- [ ] Comparação janela deslizante (`-window 1024`) vs. stop-and-wait (`-window 1`) — §6
- [ ] Mini-CDN: `probe` mostrando a escolha + impacto no desempenho — §7
- [ ] Capturas do Wireshark: seleção de servidor e ACK/retransmissão — §9
- [ ] (bônus) Dashboard web — §8 · (bônus) deploy na nuvem — [deploy/gcp](../deploy/gcp/README.md)

---

## 12. Problemas comuns

| Sintoma | Causa provável |
| --- | --- |
| `senha incorreta` | `SIGMA_PASSWORD` diferente entre cliente e servidor |
| `servidor não responde` | servidor no ar? porta/firewall liberados? endereço certo? |
| cliente não recebe PONG | porta UDP bloqueada, ou servidor subiu em `127.0.0.1` em vez de `:9000` |
| `arquivo não encontrado` | nome não existe no `-dir` do servidor (confira com `list`) |
| RTTs quase iguais no `probe` | use `-sim-delay` (local) ou a topologia local+nuvem (§7) |
| goodput baixo sem perda | janela pequena; aumente `-window` |
