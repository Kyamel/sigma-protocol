package transport

import "time"

// Stats resume uma transferência (seção 5 do enunciado: RTT, throughput, taxa
// de perda e retransmissões). Os campos são preenchidos conforme o papel: o
// emissor preenche DataSent/Retransmissions/Acks/RTT; o receptor preenche
// DataReceived/Duplicates/OutOfWindow. Corrupt é contado pelos dois.
type Stats struct {
	Blocks uint32 // total de blocos do arquivo
	Bytes  int64  // bytes úteis do arquivo

	// Emissor.
	DataSent        uint64 // DATA enviados, incluindo retransmissões
	Retransmissions uint64 // DATA reenviados (subconjunto de DataSent)
	AcksReceived    uint64 // ACKs válidos recebidos

	// Receptor.
	DataReceived uint64 // DATA novos (gravados ou guardados no buffer)
	Duplicates   uint64 // DATA repetidos (já gravados ou já no buffer)
	OutOfWindow  uint64 // DATA fora da janela de recepção (descartados sem ACK)

	// Ambos.
	Corrupt uint64 // datagramas rejeitados por wire.Decode

	// RTT amostrado pelo emissor (regra de Karn: só blocos nunca
	// retransmitidos). Zero quando não houve amostra.
	RTTMin     time.Duration
	RTTAvg     time.Duration
	RTTMax     time.Duration
	RTTSamples uint64

	Duration time.Duration // do início da transferência ao FIN_ACK
}

// Snapshot é uma amostra do estado de uma transferência ao vivo, usada pelo
// dashboard web (seção 8 do enunciado: RTT, throughput, perdas, retransmissões
// e janela atual). O emissor e o receptor preenchem os campos que cada papel
// conhece; os demais ficam zerados. File, Transfer e UpdatedAt são preenchidos
// pela aplicação (o hook do dashboard), não pelo transporte.
type Snapshot struct {
	Role     string // "emissor" ou "receptor"
	File     string // nome do arquivo (preenchido pela aplicação)
	Transfer uint64 // Transfer ID (preenchido pela aplicação)

	Blocks uint32 // total de blocos do arquivo
	Bytes  int64  // tamanho do arquivo em bytes
	Done   uint32 // blocos já concluídos em ordem (sendBase no emissor, rcvBase no receptor)

	Elapsed        time.Duration // tempo decorrido desde o primeiro bloco
	ThroughputMbps float64       // bytes concluídos * 8 / Elapsed (Mbit/s)

	// Janela.
	Window     uint32 // emissor: janela efetiva atual; receptor: janela anunciada
	PeerWindow uint32 // emissor: última janela anunciada pelo par
	Inflight   uint32 // emissor: blocos enviados ainda sem ACK

	// Confiabilidade.
	DataSent        uint64 // emissor
	Retransmissions uint64 // emissor
	AcksReceived    uint64 // emissor
	DataReceived    uint64 // receptor
	Duplicates      uint64 // receptor
	OutOfWindow     uint64 // receptor
	Corrupt         uint64 // receptor (datagramas rejeitados por wire.Decode)

	// RTT amostrado pelo emissor (regra de Karn).
	RTTAvg, RTTMin, RTTMax time.Duration
	RTTSamples             uint64

	Finished  bool      // true na última amostra (transferência concluída)
	UpdatedAt time.Time // instante da amostra (preenchido pela aplicação)
}

// rttAccumulator acumula amostras de RTT para o Stats.
type rttAccumulator struct {
	min, max, sum time.Duration
	n             uint64
}

func (a *rttAccumulator) add(rtt time.Duration) {
	if a.n == 0 || rtt < a.min {
		a.min = rtt
	}
	if rtt > a.max {
		a.max = rtt
	}
	a.sum += rtt
	a.n++
}

func (a *rttAccumulator) fill(st *Stats) {
	st.RTTSamples = a.n
	if a.n == 0 {
		return
	}
	st.RTTMin = a.min
	st.RTTMax = a.max
	st.RTTAvg = a.sum / time.Duration(a.n)
}
