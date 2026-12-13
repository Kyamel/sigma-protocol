# Mini-CDN em duas máquinas — passo a passo

Este guia descreve como executar o experimento da **seção 6 do enunciado**
(`tp-rc2.pdf`): rodar **duas instâncias do servidor em máquinas diferentes**,
deixar o cliente medir o RTT de cada uma e **selecionar automaticamente** a de
menor atraso, coletando as evidências para o relatório.

O mecanismo já está implementado (`internal/discovery` + comando `probe` do
cliente). Até agora ele só foi validado com duas portas no mesmo PC; este
documento fecha a pendência executando-o entre duas máquinas reais.

---

## 1. Precisa ser na mesma rede?

**Não.** O enunciado pede apenas "máquinas diferentes". O que o cliente precisa
é conseguir falar **UDP** com os dois servidores. Há três topologias válidas, da
mais simples à mais interessante para o relatório:

| Topologia | RTT típico | Prós | Contras |
| --------- | ---------- | ---- | ------- |
| **A. Duas máquinas na mesma LAN** (dois notebooks no Wi-Fi/cabo) | ambos baixos e parecidos (~1–5 ms) | simples, sem firewall externo, sem NAT | os RTTs ficam parecidos; talvez seja preciso **atraso artificial** em uma para a escolha ficar visível |
| **B. Uma na LAN + uma na nuvem** (AWS/Azure/GCP/Oracle) | LAN ~1–5 ms, nuvem ~20–200 ms | diferença de RTT **natural e grande**; já casa com o bônus de nuvem (seção 8) | precisa liberar a porta UDP no grupo de segurança da nuvem |
| **C. Duas regiões de nuvem** (ex.: São Paulo e Virgínia) | p.ex. ~10 ms vs ~120 ms | diferença natural, parecido com CDN real | duas instâncias pagas/gratuitas para configurar |

Recomendação: se tiver acesso a uma nuvem, use a **topologia B** — mata o item 6
e já gera dados para o bônus de nuvem. Sem nuvem, a **topologia A** funciona; use
`-sim-delay` em um dos servidores (passo 5) para criar a diferença de RTT.

> **Atalho automatizado (1 VM na nuvem + seu PC).** Há um deploy pronto para o
> Google Cloud (Always Free, uma `e2-micro` gratuita) em
> [`deploy/gcp/`](../deploy/gcp/README.md): ele cria a rede, libera a porta UDP,
> envia o servidor e o sobe via systemd. A **segunda** instância roda na sua
> própria máquina (topologia B), então basta **1 VM** — o RTT local (~ms) vs.
> nuvem (dezenas de ms) já diferencia os servidores naturalmente, sem `netem`.
> Com ele, os passos 2–5 abaixo viram `tofu apply` + `./deploy.sh`.

> **Observação sobre a diferença de RTT.** O objetivo pedagógico é mostrar que o
> cliente escolhe o servidor mais próximo. Se os dois RTTs forem praticamente
> iguais, a escolha é correta mas pouco demonstrativa. Garanta uma diferença
> perceptível (naturalmente, via topologia B/C, ou artificialmente com
> `-sim-delay`).

---

## 2. Pré-requisitos

1. **Binários nas duas máquinas servidoras e na cliente.** Dentro do repositório:

   ```sh
   # usando o ambiente nix do projeto
   nix develop path:. -c go build -o bin/sigma-server ./cmd/sigma-server
   nix develop path:. -c go build -o bin/sigma-client ./cmd/sigma-client
   ```

   Se as máquinas tiverem SO/arquitetura diferentes, faça *cross-compile*. Ex.:
   para um servidor Linux x86-64 a partir de outro SO:

   ```sh
   GOOS=linux GOARCH=amd64 nix develop path:. -c go build -o bin/sigma-server-linux ./cmd/sigma-server
   ```

   Copie o binário do servidor para as duas máquinas servidoras (ex.: `scp`).

2. **O mesmo arquivo de teste nas duas servidoras.** Para a comparação ser justa,
   as duas instâncias devem servir **o mesmo arquivo** (mesmo conteúdo → mesmo
   SHA-256). Use o arquivo de ≥ 80 MB dos experimentos. Em cada servidora:

   ```sh
   mkdir -p shared
   # coloque o mesmo arquivo de 80 MB em shared/ nas duas máquinas
   sha256sum shared/*          # confirme que o hash bate nas duas
   ```

3. **Mesma senha** nas duas servidoras (variável `SIGMA_PASSWORD`).

4. **Rede/firewall:** a porta UDP escolhida (ex.: `9000`) precisa estar acessível
   a partir da máquina cliente. Em LAN, normalmente já está. Em nuvem, **libere a
   porta UDP** no firewall do SO e no grupo de segurança/firewall da plataforma.

---

## 3. Descobrir o IP de cada servidora

Em cada máquina servidora, anote o IP que o cliente vai usar:

```sh
# Linux
ip -4 addr show | grep inet
# ou, o IP público na nuvem:
curl -s ifconfig.me
```

Chamaremos os endereços de `IP_A` e `IP_B`.

---

## 4. Subir os dois servidores

> `-bind :9000` faz o servidor ouvir em **todas as interfaces** (o padrão
> `127.0.0.1:9000` só aceita conexões locais e **não** serve para acesso remoto).

**Máquina A:**

```sh
SIGMA_PASSWORD='segredo' ./bin/sigma-server -bind :9000 -dir ./shared -v
```

**Máquina B:**

```sh
SIGMA_PASSWORD='segredo' ./bin/sigma-server -bind :9000 -dir ./shared -v
```

Cada servidor imprime `servidor no ar` e o SHA-256 de cada arquivo (esse é o
"hash original" do relatório).

---

## 5. (Opcional) Criar diferença de RTT na mesma LAN

Se as duas servidoras estão na mesma rede e os RTTs ficam quase iguais, atrase
**uma** delas artificialmente para tornar a seleção observável. Há duas formas:

- **Na aplicação (simples, portável):** suba a servidora B com atraso extra em
  cada datagrama (metade do RTT adicional em cada sentido). Para ~+80 ms de RTT:

  ```sh
  SIGMA_PASSWORD='segredo' ./bin/sigma-server -bind :9000 -dir ./shared -sim-delay 40ms -v
  ```

- **No sistema operacional (Linux, mais realista):** aplique `netem` na interface
  da servidora B:

  ```sh
  sudo tc qdisc add dev eth0 root netem delay 40ms
  # ... faça o teste ...
  sudo tc qdisc del dev eth0 root        # remova ao terminar
  ```

Deixe a servidora A **sem** atraso. Assim o cliente deve escolher a A.

---

## 6. Medir o RTT e ver a escolha (comando `probe`)

Na **máquina cliente**, liste as duas servidoras em `-servers` (separadas por
vírgula) e rode `probe`:

```sh
./bin/sigma-client -servers IP_A:9000,IP_B:9000 -pings 10 probe
```

Saída esperada (exemplo):

```
medindo RTT de 2 servidor(es) com 10 PINGs cada...
  IP_A:9000            mediana     2.14ms  respostas 10/10  [...]  elegível
  IP_B:9000            mediana    82.37ms  respostas 10/10  [...]  elegível
servidor escolhido: IP_A:9000 (menor RTT mediano: 2.14ms)
```

Guarde essa saída: é a **evidência do processo de seleção** (item 7 do enunciado).

---

## 7. Download com seleção automática + comparação

**7.1 Download deixando o cliente escolher** (mede RTT e usa o mais rápido):

```sh
./bin/sigma-client -servers IP_A:9000,IP_B:9000 -csv docs/experimentos/cdn-auto.csv get arquivo80mb.bin
```

**7.2 Download forçando a servidora lenta** (para medir o impacto), com `-server`:

```sh
./bin/sigma-client -server IP_B:9000 -csv docs/experimentos/cdn-lento.csv get arquivo80mb.bin
```

Compare, nos dois CSVs/saídas, a **duração** e o **goodput**. A diferença é o
"impacto no desempenho" pedido no relatório.

> A senha é lida de `SIGMA_PASSWORD` (exporte antes) ou solicitada no terminal.
> O cliente confere o **SHA-256** ao final; ele deve bater com o hash impresso
> pelos servidores.

---

## 8. Dashboard web ao vivo (opcional, bônus)

Para visualizar RTT, throughput, perdas, retransmissões e janela durante o
download, suba o dashboard. O **servidor** é o emissor no download, então é nele
que todas as métricas aparecem:

```sh
# na servidora escolhida
SIGMA_PASSWORD='segredo' ./bin/sigma-server -bind :9000 -dir ./shared -dashboard :8080
# abra http://IP_DA_SERVIDORA:8080 no navegador e rode o get do cliente
```

Veja `docs/dashboard.md` para detalhes.

---

## 9. Capturas no Wireshark (item 7)

Na máquina cliente, capture na interface usada (ex.: `eth0`/`wlan0`; na nuvem,
a interface pública). Filtro para enxergar só o Sigma nas portas do teste:

```
udp.port == 9000
```

Para decodificar os campos do cabeçalho Sigma, carregue o dissector
`docs/experimentos/sigma.lua` (Wireshark → *Analyze → Reload Lua Plugins*).

Mostre no relatório:

- **Seleção de servidor:** os `PING`/`PONG` indo às duas IPs e, logo depois, o
  `GET` dirigido **apenas** à servidora escolhida.
- **ACKs e retransmissões:** um `DATA`, seu `ACK`, e algum `DATA` retransmitido
  (force perdas com `-sim-loss 0.05` no cliente ou no servidor, se quiser
  garantir retransmissões na captura).

---

## 10. Respostas que o relatório precisa conter (seção 6)

1. **Qual servidor foi escolhido?** → o de menor RTT mediano no `probe`
   (passo 6), com os valores medidos.
2. **Qual o impacto no desempenho?** → compare duração e goodput do download
   automático (7.1) contra o forçado na servidora lenta (7.2).
3. **Relação com o mapeamento de CDNs?** → o cliente mede o atraso e escolhe o
   destino mais próximo entre os elegíveis, como uma CDN direciona o usuário ao
   *edge* mais próximo. Diferença: CDNs reais usam DNS/anycast e também
   consideram carga, capacidade, saúde e localização do conteúdo — aqui a decisão
   é só por RTT medido ativamente pelo cliente (ver `docs/aplicacao.md`).

---

## 11. Checklist de problemas comuns

- **Cliente não recebe PONG / "nenhum servidor disponível":** porta UDP bloqueada
  por firewall (SO ou nuvem), ou servidor subiu com `127.0.0.1` em vez de `:9000`.
- **`senha incorreta`:** `SIGMA_PASSWORD` diferente entre cliente e servidor.
- **`arquivo não encontrado`:** o nome pedido no `get` não existe no `-dir` da
  servidora (confira com `./bin/sigma-client ... list`).
- **Hashes diferem entre as servidoras:** os arquivos em `shared/` não são
  idênticos; copie o mesmo arquivo para as duas.
- **RTTs quase iguais:** use a topologia B/C ou `-sim-delay` (passo 5).
