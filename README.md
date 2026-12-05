# 🌊 Defesa Civil — Planejamento de Evacuação com Prolog

Protótipo de apoio à decisão para a Defesa Civil em cenários de chuvas extremas (El Niño). O sistema decide **quais famílias vão para quais abrigos**, por qual **rota segura**, respeitando prioridades, acessibilidade, pets, capacidade e limites de distância.

A lógica de negócio fica 100% em **SWI-Prolog**; a interface em **Python (Tkinter)** apenas envia pedidos em JSON e exibe as respostas.

## ✨ Funcionalidades

- **Cenários de El Niño** (`normal`, `moderado`, `forte`, `extremo`) ou chuva personalizada em mm, que inferem automaticamente vias `livre`, `alagada` ou `bloqueada` (por altitude dos bairros, vias elevadas e risco de deslizamento).
- **Prioridade das famílias** por pontuação (PcD, idosos, crianças e nº de pessoas).
- **Rotas seguras** por busca em profundidade sem ciclos, com suporte a diferentes veículos (`carro_comum` não atravessa vias alagadas; `viatura_4x4` atravessa com custo dobrado) e **cache de rotas** pré-calculadas.
- **Dois métodos de planejamento:**
  - **Guloso + Backtracking:** atende por ordem de prioridade e rearranja alocações quando necessário.
  - **Otimização global com CLP(FD):** minimiza a penalidade de famílias não alocadas e a distância total.
- **Explicabilidade:** motivo de cada abrigo descartado e de cada família não alocada.
- **Auditoria independente** (`plano_valido/2`) e **cálculo de déficit de vagas** (gerais, PcD, pets e bloqueio de vias).
- **Testes automáticos** (plunit) e **benchmark** de desempenho.

## 📁 Estrutura

| Arquivo | Descrição |
|---|---|
| `defesa_civil.pl` | Motor de inferência: fatos, regras, rotas, planejamento (Guloso e CLP(FD)) e ponte JSON |
| `testes_e_experimentos.pl` | Testes unitários (plunit), casos-limite e benchmark |
| `interface.py` | Interface gráfica Tkinter que se comunica com o `swipl` via `subprocess` |

## ⚙️ Requisitos

- [SWI-Prolog](https://www.swi-prolog.org/Download.html) (com `swipl` no PATH)
- Python 3.8+ com Tkinter (já incluso na instalação padrão do Python)

Não há dependências externas em Python.

## ▶️ Como executar

### Interface gráfica
```bash
python interface.py
```

### Terminal do SWI-Prolog
```prolog
?- [defesa_civil].
?- executar_simulacao.
?- executar_simulacao(clpfd, viatura_4x4).
?- comparar_metodos.     % Guloso vs CLP(FD) no cenário atual
?- comparar_cenarios.    % 4 cenários x 2 veículos x 2 métodos
```

### Testes e benchmark
```prolog
?- [testes_e_experimentos].
?- run_tests.
?- executar_benchmark.
?- rodar_tudo.           % testes + comparação + benchmark
```

## 🧠 Como funciona

1. **Chuva → vias:** `NivelAgua = ChuvaMm / 25`. Vias de bairros com altitude ≤ nível da água alagam; encostas com risco bloqueiam a partir do limite de chuva; a via elevada só alaga em cheias extremas.
2. **Prioridade:** `PcD (50) + Idoso (30) + Criança (20) + 5 × pessoas`.
3. **Compatibilidade:** abrigo precisa ser acessível a PcD e aceitar pets quando necessário, ter vaga, rota segura e distância ≤ 15 km (famílias com PcD/idoso) ou 25 km (demais).
4. **Planejamento:** Guloso com backtracking ou CLP(FD) com `labeling([min(Custo), ff, down])`.

> Os pesos e limites são **parâmetros didáticos** ajustáveis no topo de `defesa_civil.pl`, não valores normativos.

## 🗺️ Cenário de exemplo

- **6 bairros:** Centro, Região Portuária, Zona Sul, Vila Nova, Bairro Alto e Parque Verde
- **4 abrigos:** Parque, Ginásio, Escola e Igreja (com acessibilidade PcD e aceitação de pets variadas)
- **7 famílias** com perfis diferentes de vulnerabilidade

## ⚠️ Limitações

Base fictícia de pequeno porte, pesos heurísticos, modelo simplificado de enchente (altitude × chuva) e sem roteamento multi-viagem em tempo real.

## 👥 Autoria

Projeto acadêmico desenvolvido por **Camila**  — [@camilaabmf](https://github.com/camilaabmf)
**Júlia** — [@ juli4mf](https://github.com/juli4mf)
**Palloma** — [@palloma-fm](https://github.com/palloma-fm)
 — Lógica aplicada à computação/UFPB.
