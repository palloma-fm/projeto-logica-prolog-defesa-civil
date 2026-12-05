:- encoding(utf8).
/* ============================================================================
   SISTEMA DE APOIO A DECISAO - DEFESA CIVIL (ENCHENTES EL NINO - SUL DO BRASIL)
   Camada Logica / Motor de Inferencia em SWI-Prolog (defesa_civil.pl)
   ============================================================================
   Responsabilidades deste modulo:
     1. Base de conhecimento (bairros, altitudes, malha viaria, abrigos, familias).
     2. Inferencia do cenario El Nino (chuva -> alagamentos e deslizamentos).
     3. Calculo de prioridade com parametros ajustaveis e ordenacao recursiva.
     4. Busca de rotas seguras diferenciando vias 'alagada' e 'bloqueada' por
        tipo de veiculo, com pre-calculo (cache) de rotas para desempenho.
     5. Planejamento em lote por dois metodos comparaveis:
          - 'guloso': alocacao por prioridade + backtracking quando ha conflito.
          - 'clpfd' : otimizacao global com Programacao por Restricoes (CLP(FD)).
     6. Explicacao transparente: motivos de nao alocacao e abrigos descartados.
     7. Interface JSON via stdio (library(http/json)) para a UI Python. 
   ============================================================================ */

:- use_module(library(http/json)).
:- use_module(library(clpfd)).

% Permite alteracao dinamica das vias em tempo real, alem de cenarios de teste/benchmark.
:- dynamic via/4.
:- dynamic ocupacao_atual/2.
:- dynamic familia/8.

/* ============================================================================
   1. PARAMETROS AJUSTAVEIS DE EXEMPLO (SEM VALOR NORMATIVO OFICIAL)
   ============================================================================
   Estes pesos sao parametros de exemplo para fins educacionais e podem ser
   calibrados conforme protocolos oficiais da Defesa Civil.
   ============================================================================ */

parametro_peso(pcd,        50).
parametro_peso(idoso,      30).
parametro_peso(crianca,    20).
parametro_peso(por_pessoa,  5).

% Limite maximo de deslocamento seguro (em km efetivos):
% familias com PcD ou Idoso tem limite menor para evitar exposicao prolongada.
parametro_limite_km(vulneravel, 15).
parametro_limite_km(padrao,     25).

% Chuva padrao do cenario El Nino (mm em 24h) usada na base inicial.
chuva_padrao_el_nino(120).

/* ============================================================================
   2. BASE DE CONHECIMENTO (CENARIO FICTICIO REALISTA - SUL DO BRASIL)
   ============================================================================ */

% bairro(Id, NomeLegivel)
bairro(centro,       'Centro (Baixada)').
bairro(porto,        'Regiao Portuaria').
bairro(zona_sul,     'Zona Sul').
bairro(vila_nova,    'Vila Nova').
bairro(bairro_alto,  'Bairro Alto').
bairro(parque_verde, 'Parque Verde').

% altitude_bairro(BairroId, AltitudeMetros)
% Usada para inferir quais vias alagam conforme o volume de chuva (El Nino).
altitude_bairro(porto,         3).
altitude_bairro(centro,        6).
altitude_bairro(zona_sul,     12).
altitude_bairro(vila_nova,    18).
altitude_bairro(parque_verde, 32).
altitude_bairro(bairro_alto,  45).

% via_elevada(Origem, Destino) - ponte/rodovia elevada que so alaga em cheias extremas (>= 9m).
via_elevada(porto, zona_sul).

% risco_deslizamento(Origem, Destino, ChuvaMinimaMm) - encosta sujeita a bloqueio total.
risco_deslizamento(centro, bairro_alto, 120).

% via(Origem, Destino, DistanciaKm, Status)
% Status possiveis: livre | alagada | bloqueada
% Cada fato representa uma via bidirecional (tratada em via_conectada/4).
via(porto,       centro,       2, alagada).    % Margem baixa inundada
via(porto,       zona_sul,     4, livre).      % Ponte elevada permanece livre ate 225mm
via(porto,       vila_nova,    6, alagada).    % Acesso norte inundado
via(centro,      vila_nova,    3, livre).
via(centro,      bairro_alto,  5, bloqueada).  % Deslizamento de encosta
via(zona_sul,    vila_nova,    5, livre).
via(zona_sul,    parque_verde, 7, livre).
via(vila_nova,   bairro_alto,  4, livre).
via(vila_nova,   parque_verde, 6, livre).
via(bairro_alto, parque_verde, 3, livre).

% abrigo(Id, Bairro, CapacidadeTotal, AcessivelPcD, AceitaPets)
abrigo(abrigo_parque,  parque_verde, 10, sim, sim).
abrigo(abrigo_ginasio, bairro_alto,  10, sim, nao).
abrigo(abrigo_escola,  vila_nova,     9, nao, sim).
abrigo(abrigo_igreja,  zona_sul,      5, nao, nao).

% nome_abrigo(AbrigoId, NomeLegivel)
nome_abrigo(abrigo_parque,  'Centro de Eventos Parque Verde').
nome_abrigo(abrigo_ginasio, 'Ginasio Municipal Bairro Alto').
nome_abrigo(abrigo_escola,  'Escola Estadual Vila Nova').
nome_abrigo(abrigo_igreja,  'Salao Paroquial Zona Sul').
:- dynamic ocupacao_atual/2.

% ocupacao_atual(AbrigoId, PessoasJaAbrigadas)
ocupacao_atual(abrigo_parque,  1).  % Restam 9 vagas
ocupacao_atual(abrigo_ginasio, 2).  % Restam 8 vagas
ocupacao_atual(abrigo_escola,  2).  % Restam 7 vagas
ocupacao_atual(abrigo_igreja,  1).  % Restam 4 vagas
:- dynamic familia/8. 

% familia(Id, NomeResponsavel, BairroOrigem, NumPessoas, Idoso, Crianca, PcD, Pet)
familia(f1, 'Maria Silva',     centro,    4, sim, sim, sim, sim).
familia(f2, 'Joao Santos',     porto,     3, sim, nao, sim, nao).
familia(f3, 'Ana Costa',       vila_nova, 5, nao, sim, nao, sim).
familia(f4, 'Carlos Oliveira', centro,    4, sim, nao, nao, nao).
familia(f5, 'Lucia Ferreira',  porto,     4, nao, sim, sim, nao).
familia(f6, 'Pedro Almeida',   zona_sul,  5, nao, nao, nao, sim).
familia(f7, 'Marcos Souza',    centro,    4, nao, nao, nao, nao).

/* ============================================================================
   3. MANIPULACAO DINAMICA DA MALHA VIARIA E CENARIO EL NINO
   ============================================================================ */

% via_conectada(?A, ?B, ?Distancia, ?Status)
via_conectada(A, B, Dist, Status) :-
    via(A, B, Dist, Status).
via_conectada(A, B, Dist, Status) :-
    via(B, A, Dist, Status).

% atualizar_via(+Origem, +Destino, +NovoStatus)
atualizar_via(Origem, Destino, NovoStatus) :-
    member(NovoStatus, [livre, alagada, bloqueada]),
    retract(via(Origem, Destino, Dist, _)), !,
    assertz(via(Origem, Destino, Dist, NovoStatus)).
atualizar_via(Origem, Destino, NovoStatus) :-
    member(NovoStatus, [livre, alagada, bloqueada]),
    retract(via(Destino, Origem, Dist, _)), !,
    assertz(via(Destino, Origem, Dist, NovoStatus)).

% aplicar_atualizacoes_vias(+ListaAtualizacoes)
aplicar_atualizacoes_vias([]).
aplicar_atualizacoes_vias([via_status(O, D, S)|Resto]) :-
    (   atualizar_via(O, D, S) -> true ; true ),
    aplicar_atualizacoes_vias(Resto).

% inferir_status_via(+Origem, +Destino, +ChuvaMm, -NovoStatus)
% Infere o status de uma via a partir do volume de chuva e das caracteristicas fisicas:
%   1) Deslizamento bloqueia totalmente a via se ChuvaMm >= ChuvaMinima.
%   2) Nivel da agua (ChuvaMm / 25): via elevada so alaga se NivelAgua >= 9m;
%      vias comuns alagam se a altitude de Origem ou Destino for =< NivelAgua.
%   3) Caso contrario, a via permanece livre.
inferir_status_via(O, D, ChuvaMm, bloqueada) :-
    (   risco_deslizamento(O, D, Limite)
    ;   risco_deslizamento(D, O, Limite)
    ),
    ChuvaMm >= Limite, !.
inferir_status_via(O, D, ChuvaMm, alagada) :-
    NivelAgua is ChuvaMm / 25,
    (   (via_elevada(O, D) ; via_elevada(D, O))
    ->  NivelAgua >= 9
    ;   altitude_bairro(O, AltO),
        altitude_bairro(D, AltD),
        (AltO =< NivelAgua ; AltD =< NivelAgua)
    ), !.
inferir_status_via(_, _, _, livre).

% aplicar_cenario_el_nino(+ChuvaMm)
% Atualiza dinamicamente todas as vias da base de conhecimento conforme a chuva.
aplicar_cenario_el_nino(ChuvaMm) :-
    findall(via(O, D, Dist), via(O, D, Dist, _), ListaVias),
    recalcular_vias_chuva(ListaVias, ChuvaMm).

% Cenarios nomeados de El Nino (chuva observada em 24h)
cenario_el_nino(normal,    40).
cenario_el_nino(moderado, 100).
cenario_el_nino(forte,    160).
cenario_el_nino(extremo,  225).

aplicar_cenario_nomeado(NomeCenario) :-
    cenario_el_nino(NomeCenario, ChuvaMm),
    aplicar_cenario_el_nino(ChuvaMm).

recalcular_vias_chuva([], _).
recalcular_vias_chuva([via(O, D, _)|Resto], ChuvaMm) :-
    inferir_status_via(O, D, ChuvaMm, NovoStatus),
    atualizar_via(O, D, NovoStatus),
    recalcular_vias_chuva(Resto, ChuvaMm).

/* ============================================================================
   4. CALCULO E ORDENACAO DE PRIORIDADE DE RESGATE
   ============================================================================ */

pontuar_fator(sim, Tipo, Valor) :- parametro_peso(Tipo, Valor).
pontuar_fator(nao, _, 0).

% prioridade_familia(+FamiliaId, -Pontuacao)
prioridade_familia(FamiliaId, Pontuacao) :-
    familia(FamiliaId, _, _, NumPessoas, Idoso, Crianca, PcD, _),
    pontuar_fator(PcD, pcd, PPcD),
    pontuar_fator(Idoso, idoso, PIdoso),
    pontuar_fator(Crianca, crianca, PCrianca),
    parametro_peso(por_pessoa, PesoPessoa),
    Pontuacao is PPcD + PIdoso + PCrianca + (NumPessoas * PesoPessoa).

% familias_priorizadas(-ListaOrdenadaIds)
% Ordena da maior para a menor prioridade usando Insertion Sort recursivo.
familias_priorizadas(ListaOrdenada) :-
    findall(Id, familia(Id, _, _, _, _, _, _, _), Ids),
    ordenar_por_prioridade(Ids, ListaOrdenada).

ordenar_por_prioridade([], []).
ordenar_por_prioridade([F|Resto], Ordenada) :-
    ordenar_por_prioridade(Resto, RestoOrd),
    inserir_por_prioridade(F, RestoOrd, Ordenada).

inserir_por_prioridade(F, [], [F]).
inserir_por_prioridade(F, [H|T], [F, H|T]) :-
    prioridade_familia(F, PF),
    prioridade_familia(H, PH),
    PF >= PH, !.
inserir_por_prioridade(F, [H|T], [H|T2]) :-
    inserir_por_prioridade(F, T, T2).

/* ============================================================================
   5. BUSCA DE ROTAS SEGURAS POR TIPO DE VEICULO E CACHE DE ROTAS
   ============================================================================ */

% pode_trafegar(+StatusVia, +TipoVeiculo, -FatorCusto)
% Diferencia claramente 'alagada' de 'bloqueada':
%   - 'livre'    : qualquer veiculo trafega com custo 1x.
%   - 'alagada'  : apenas 'viatura_4x4' trafega, com penalidade de 2x na distancia efetiva.
%   - 'bloqueada': intransitavel para todos os veiculos (nao unifica).
pode_trafegar(livre, _, 1).
pode_trafegar(alagada, viatura_4x4, 2).

% via_transitavel(+A, +B, +TipoVeiculo, -CustoTrecho)
via_transitavel(A, B, TipoVeiculo, CustoTrecho) :-
    via_conectada(A, B, DistKm, Status),
    pode_trafegar(Status, TipoVeiculo, Fator),
    CustoTrecho is DistKm * Fator.

% rota_segura_veiculo(+Origem, +Destino, +TipoVeiculo, -Caminho, -CustoTotal)
% Busca em profundidade com acumulador de visitados (\+ member) evitando ciclos.
rota_segura_veiculo(Origem, Destino, TipoVeiculo, Caminho, CustoTotal) :-
    bairro(Origem, _),
    bairro(Destino, _),
    rota_segura_rec(Origem, Destino, TipoVeiculo, [Origem], 0, CaminhoInv, CustoTotal),
    reverse(CaminhoInv, Caminho).

rota_segura_rec(Atual, Atual, _, Visitados, CustoAcum, Visitados, CustoAcum).
rota_segura_rec(Atual, Destino, TipoVeiculo, Visitados, CustoAcum, CaminhoFinal, CustoFinal) :-
    Atual \= Destino,
    via_transitavel(Atual, Proximo, TipoVeiculo, CustoTrecho),
    \+ member(Proximo, Visitados),
    NovoCusto is CustoAcum + CustoTrecho,
    rota_segura_rec(Proximo, Destino, TipoVeiculo, [Proximo|Visitados], NovoCusto, CaminhoFinal, CustoFinal).

% Atalho classico (4 argumentos) assumindo carro comum (apenas vias 'livre').
rota_segura(Origem, Destino, Caminho, DistanciaTotal) :-
    rota_segura_veiculo(Origem, Destino, carro_comum, Caminho, DistanciaTotal).

% melhor_rota_segura_veiculo(+Origem, +Destino, +TipoVeiculo, -MelhorCaminho, -MenorCusto)
melhor_rota_segura_veiculo(Origem, Destino, TipoVeiculo, MelhorCaminho, MenorCusto) :-
    findall(Custo-Cam, rota_segura_veiculo(Origem, Destino, TipoVeiculo, Cam, Custo), Rotas),
    Rotas = [Primeira|Resto],
    selecionar_menor_par(Resto, Primeira, MenorCusto-MelhorCaminho).

melhor_rota_segura(Origem, Destino, MelhorCaminho, MenorDistancia) :-
    melhor_rota_segura_veiculo(Origem, Destino, carro_comum, MelhorCaminho, MenorDistancia).

selecionar_menor_par([], Melhor, Melhor).
selecionar_menor_par([D-V|T], DAtual-_, MelhorFinal) :-
    D < DAtual, !,
    selecionar_menor_par(T, D-V, MelhorFinal).
selecionar_menor_par([_|T], MelhorAtual, MelhorFinal) :-
    selecionar_menor_par(T, MelhorAtual, MelhorFinal).

% precalcular_rotas(+TipoVeiculo, -CacheRotas)
% Pre-calcula uma unica vez a melhor rota entre cada par (BairroOrigem, BairroAbrigo).
% Evita re-enumerar caminhos no grafo durante o backtracking do planejamento.
precalcular_rotas(TipoVeiculo, CacheRotas) :-
    findall(BOrig, familia(_, _, BOrig, _, _, _, _, _), OrigensBrutas),
    sort(OrigensBrutas, Origens),
    findall(BDest, abrigo(_, BDest, _, _, _), DestinosBrutos),
    sort(DestinosBrutos, Destinos),
    findall(rota_cache(O, D, Cam, Dist), (
        member(O, Origens),
        member(D, Destinos),
        melhor_rota_segura_veiculo(O, D, TipoVeiculo, Cam, Dist)
    ), CacheRotas).

obter_rota_cache(O, D, CacheRotas, Cam, Dist) :-
    member(rota_cache(O, D, Cam, Dist), CacheRotas), !.

/* ============================================================================
   6. VALIDACAO DE COMPATIBILIDADE, LIMITE DE DISTANCIA E VAGAS
   ============================================================================ */

vagas_iniciais(ListaVagas) :-
    findall(vagas(Id, Disponiveis), (
        abrigo(Id, _, CapTotal, _, _),
        ocupacao_atual(Id, Ocup),
        Disponiveis is max(0, CapTotal - Ocup)
    ), ListaVagas).

compativel_pcd(nao, _).
compativel_pcd(sim, sim).

compativel_pet(nao, _).
compativel_pet(sim, sim).

abrigo_atende_perfil(FamiliaId, AbrigoId) :-
    familia(FamiliaId, _, _, _, _, _, TemPcD, TemPet),
    abrigo(AbrigoId, _, _, AcessivelPcD, AceitaPets),
    compativel_pcd(TemPcD, AcessivelPcD),
    compativel_pet(TemPet, AceitaPets).

% limite_deslocamento_familia(+FamiliaId, -MaxKm)
% Restricao realista: familias com PcD ou Idoso tem limite reduzido (15 km).
limite_deslocamento_familia(FamiliaId, MaxKm) :-
    familia(FamiliaId, _, _, _, Idoso, _, PcD, _),
    (   (PcD == sim ; Idoso == sim)
    ->  parametro_limite_km(vulneravel, MaxKm)
    ;   parametro_limite_km(padrao, MaxKm)
    ).

dentro_limite_deslocamento(FamiliaId, Dist) :-
    limite_deslocamento_familia(FamiliaId, MaxKm),
    Dist =< MaxKm.

abrigo_compativel(FamiliaId, AbrigoId, VagasAtuais) :-
    familia(FamiliaId, _, _, NumPessoas, _, _, _, _),
    abrigo_atende_perfil(FamiliaId, AbrigoId),
    member(vagas(AbrigoId, Disponiveis), VagasAtuais),
    Disponiveis >= NumPessoas.

abrigo_compativel(FamiliaId, AbrigoId) :-
    vagas_iniciais(Vagas),
    abrigo_compativel(FamiliaId, AbrigoId, Vagas).

atualizar_vagas(AbrigoId, Qtd, [vagas(AbrigoId, Disp)|T], [vagas(AbrigoId, NovoDisp)|T]) :-
    Disp >= Qtd, !,
    NovoDisp is Disp - Qtd.
atualizar_vagas(AbrigoId, Qtd, [H|T], [H|T2]) :-
    atualizar_vagas(AbrigoId, Qtd, T, T2).

/* ============================================================================
   7. METODO A: PLANEJAMENTO GULOSO POR PRIORIDADE COM BACKTRACKING
   ============================================================================ */

ordenar_opcoes_por_distancia([], []).
ordenar_opcoes_por_distancia([Op|Resto], Ordenada) :-
    ordenar_opcoes_por_distancia(Resto, RestoOrd),
    inserir_por_distancia(Op, RestoOrd, Ordenada).

inserir_por_distancia(Op, [], [Op]).
inserir_por_distancia(D1-V1, [D2-V2|T], [D1-V1, D2-V2|T]) :-
    D1 =< D2, !.
inserir_por_distancia(Op, [H|T], [H|T2]) :-
    inserir_por_distancia(Op, T, T2).

alocar_familia(FamiliaId, AbrigoId, Rota, Distancia) :-
    vagas_iniciais(Vagas),
    precalcular_rotas(carro_comum, Cache),
    alocar_familia_com_cache(FamiliaId, Vagas, Cache, AbrigoId, Rota, Distancia, _).

alocar_familia_com_cache(FamiliaId, VagasIn, CacheRotas, AbrigoId, Rota, Distancia, VagasOut) :-
    familia(FamiliaId, _, BairroOrigem, NumPessoas, _, _, _, _),
    findall(Dist-opcao(AId, Cam, Dist), (
        abrigo_compativel(FamiliaId, AId, VagasIn),
        abrigo(AId, BairroAbrigo, _, _, _),
        obter_rota_cache(BairroOrigem, BairroAbrigo, CacheRotas, Cam, Dist),
        dentro_limite_deslocamento(FamiliaId, Dist)
    ), OpcoesBrutas),
    ordenar_opcoes_por_distancia(OpcoesBrutas, OpcoesOrdenadas),
    member(_-opcao(AbrigoId, Rota, Distancia), OpcoesOrdenadas),
    atualizar_vagas(AbrigoId, NumPessoas, VagasIn, VagasOut).

alocar_todas([], _, Vagas, [], Vagas).
alocar_todas([Fam|Resto], CacheRotas, VagasIn, [alocacao(Fam, AbrigoId, Rota, Dist)|PlanoResto], VagasOut) :-
    alocar_familia_com_cache(Fam, VagasIn, CacheRotas, AbrigoId, Rota, Dist, VagasMid),
    alocar_todas(Resto, CacheRotas, VagasMid, PlanoResto, VagasOut).

% Variante sem cache (calcula melhor rota no grafo a cada tentativa) para benchmark.
alocar_familia_sem_cache(FamiliaId, VagasIn, TipoVeiculo, AbrigoId, Rota, Distancia, VagasOut) :-
    familia(FamiliaId, _, BairroOrigem, NumPessoas, _, _, _, _),
    findall(Dist-opcao(AId, Cam, Dist), (
        abrigo_compativel(FamiliaId, AId, VagasIn),
        abrigo(AId, BairroAbrigo, _, _, _),
        melhor_rota_segura_veiculo(BairroOrigem, BairroAbrigo, TipoVeiculo, Cam, Dist),
        dentro_limite_deslocamento(FamiliaId, Dist)
    ), OpcoesBrutas),
    ordenar_opcoes_por_distancia(OpcoesBrutas, OpcoesOrdenadas),
    member(_-opcao(AbrigoId, Rota, Distancia), OpcoesOrdenadas),
    atualizar_vagas(AbrigoId, NumPessoas, VagasIn, VagasOut).

alocar_todas_sem_cache([], _, Vagas, [], Vagas).
alocar_todas_sem_cache([Fam|Resto], TipoVeiculo, VagasIn, [alocacao(Fam, AbrigoId, Rota, Dist)|PlanoResto], VagasOut) :-
    alocar_familia_sem_cache(Fam, VagasIn, TipoVeiculo, AbrigoId, Rota, Dist, VagasMid),
    alocar_todas_sem_cache(Resto, TipoVeiculo, VagasMid, PlanoResto, VagasOut).

planejar_guloso(Familias, TipoVeiculo, CacheRotas, Alocacoes, NaoAlocadas, VagasFinais) :-
    vagas_iniciais(VagasInit),
    planejar_incremental(Familias, CacheRotas, TipoVeiculo, [], [], VagasInit, [], Alocacoes, NaoAlocRev, VagasFinais),
    reverse(NaoAlocRev, NaoAlocadas).

planejar_incremental([], _, _, _, PlanoAceito, VagasAtuais, NaoAloc, PlanoAceito, NaoAloc, VagasAtuais).
planejar_incremental([Fam|Resto], CacheRotas, TipoVeiculo, Aceitas, _, _, NaoAlocAcum, PlanoFinal, NaoAlocFinal, VagasFinais) :-
    append(Aceitas, [Fam], NovasAceitas),
    vagas_iniciais(VagasBase),
    alocar_todas(NovasAceitas, CacheRotas, VagasBase, NovoPlano, NovasVagas), !,
    planejar_incremental(Resto, CacheRotas, TipoVeiculo, NovasAceitas, NovoPlano, NovasVagas, NaoAlocAcum, PlanoFinal, NaoAlocFinal, VagasFinais).
planejar_incremental([Fam|Resto], CacheRotas, TipoVeiculo, Aceitas, PlanoAceito, VagasAtuais, NaoAlocAcum, PlanoFinal, NaoAlocFinal, VagasFinais) :-
    diagnosticar_nao_alocacao(Fam, CacheRotas, VagasAtuais, Motivo),
    planejar_incremental(Resto, CacheRotas, TipoVeiculo, Aceitas, PlanoAceito, VagasAtuais, [nao_alocada(Fam, Motivo)|NaoAlocAcum], PlanoFinal, NaoAlocFinal, VagasFinais).

/* ============================================================================
   8. METODO B: OTIMIZACAO GLOBAL COM CLP(FD) (library(clpfd))
   ============================================================================
   Modelagem simples e explicavel:
     - Cada familia recebe uma variavel inteira X_i:
         0 = nao alocada | 1..M = indice do abrigo escolhido.
     - O dominio de X_i contem apenas 0 e os abrigos compativeis e alcancaveis.
     - Restricao de capacidade por abrigo J:
         soma de (Pessoas_i * (X_i #= J)) =< VagasDisponiveis_J.
     - Objetivo minimizado por labeling([min(CustoTotal), ff], Vars):
         1) Penalidade alta (100000 + Score*100) se X_i #= 0, garantindo que
            familias de maior prioridade entrem primeiro no plano.
         2) Soma das distancias percorridas pelas familias alocadas.
   ============================================================================ */

planejar_clpfd(Familias, CacheRotas, Alocacoes, NaoAlocadas, VagasFinais) :-
    findall(AId, abrigo(AId, _, _, _, _), ListaAbrigos),
    numerar_lista(ListaAbrigos, 1, AbrigosNumerados),
    montar_variaveis_familias(Familias, AbrigosNumerados, CacheRotas, InfosFam),
    aplicar_restricoes_capacidade(AbrigosNumerados, InfosFam),
    montar_funcao_objetivo(InfosFam, ListaCustos),
    sum(ListaCustos, #=, CustoTotal),
    extrair_variaveis(InfosFam, Vars),
    labeling([min(CustoTotal), ff, down], Vars),
    vagas_iniciais(VagasInit),
    extrair_resultado_clpfd(InfosFam, CacheRotas, VagasInit, Alocacoes, NaoAlocadas, VagasFinais).

numerar_lista([], _, []).
numerar_lista([H|T], Idx, [Idx-H|T2]) :-
    Prox is Idx + 1,
    numerar_lista(T, Prox, T2).

montar_variaveis_familias([], _, _, []).
montar_variaveis_familias([FId|Resto], AbrigosNum, CacheRotas, [info_fam(FId, Pessoas, Score, Ops, X)|InfosResto]) :-
    familia(FId, _, BairroOrigem, Pessoas, _, _, _, _),
    prioridade_familia(FId, Score),
    findall(op(Idx, AId, Rota, Dist), (
        member(Idx-AId, AbrigosNum),
        abrigo_atende_perfil(FId, AId),
        abrigo(AId, BairroAbrigo, _, _, _),
        obter_rota_cache(BairroOrigem, BairroAbrigo, CacheRotas, Rota, Dist),
        dentro_limite_deslocamento(FId, Dist)
    ), Ops),
    findall(Idx, member(op(Idx, _, _, _), Ops), IndsValidos),
    lista_para_dominio([0|IndsValidos], Dominio),
    X in Dominio,
    montar_variaveis_familias(Resto, AbrigosNum, CacheRotas, InfosResto).

lista_para_dominio([V], V) :- !.
lista_para_dominio([V|Vs], V \/ Resto) :-
    lista_para_dominio(Vs, Resto).

aplicar_restricoes_capacidade([], _).
aplicar_restricoes_capacidade([Idx-AId|Resto], InfosFam) :-
    abrigo(AId, _, CapTotal, _, _),
    ocupacao_atual(AId, Ocup),
    VagasDisp is max(0, CapTotal - Ocup),
    contribuicoes_no_abrigo(InfosFam, Idx, Contribs),
    sum(Contribs, #=, TotalNoAbrigo),
    TotalNoAbrigo #=< VagasDisp,
    aplicar_restricoes_capacidade(Resto, InfosFam).

contribuicoes_no_abrigo([], _, []).
contribuicoes_no_abrigo([info_fam(_, Pessoas, _, _, X)|Resto], AbrigoIdx, [Contrib|Cs]) :-
    B #<==> (X #= AbrigoIdx),
    Contrib #= B * Pessoas,
    contribuicoes_no_abrigo(Resto, AbrigoIdx, Cs).

montar_funcao_objetivo([], []).
montar_funcao_objetivo([info_fam(_, _, Score, Ops, X)|Resto], [CustoNao|CustosTodos]) :-
    BNao #<==> (X #= 0),
    Penalidade is 100000 + (Score * 100),
    CustoNao #= BNao * Penalidade,
    custos_opcoes_familia(Ops, X, CustosOps),
    montar_funcao_objetivo(Resto, CustosResto),
    append(CustosOps, CustosResto, CustosTodos).

custos_opcoes_familia([], _, []).
custos_opcoes_familia([op(Idx, _, _, Dist)|Resto], X, [CustoOp|Cs]) :-
    BOp #<==> (X #= Idx),
    CustoOp #= BOp * Dist,
    custos_opcoes_familia(Resto, X, Cs).

extrair_variaveis([], []).
extrair_variaveis([info_fam(_, _, _, _, X)|Resto], [X|Vars]) :-
    extrair_variaveis(Resto, Vars).

extrair_resultado_clpfd([], _, Vagas, [], [], Vagas).
extrair_resultado_clpfd([info_fam(FId, Pessoas, _, Ops, X)|Resto], CacheRotas, VagasIn, Alocs, NaoAlocs, VagasOut) :-
    X > 0, !,
    member(op(X, AId, Rota, Dist), Ops),
    atualizar_vagas(AId, Pessoas, VagasIn, VagasMid),
    Alocs = [alocacao(FId, AId, Rota, Dist)|AlocsResto],
    extrair_resultado_clpfd(Resto, CacheRotas, VagasMid, AlocsResto, NaoAlocs, VagasOut).
extrair_resultado_clpfd([info_fam(FId, _, _, _, 0)|Resto], CacheRotas, VagasIn, Alocs, [nao_alocada(FId, Motivo)|NaoResto], VagasOut) :-
    extrair_resultado_clpfd(Resto, CacheRotas, VagasIn, Alocs, NaoRestoMid, VagasOut),
    % Diagnostica usando as vagas finais calculadas no plano
    diagnosticar_nao_alocacao(FId, CacheRotas, VagasOut, Motivo),
    NaoResto = NaoRestoMid.

/* ============================================================================
   9. EXPLICACAO TRANSPARENTE (NAO ALOCADAS E ABRIGOS DESCARTADOS)
   ============================================================================ */

diagnosticar_nao_alocacao(Fam, CacheRotas, VagasAtuais, Motivo) :-
    familia(Fam, _, BairroOrigem, _, _, _, _, _),
    (   \+ abrigo_atende_perfil(Fam, _)
    ->  Motivo = perfil_incompativel
    ;   \+ (abrigo_atende_perfil(Fam, A),
            abrigo(A, BairroA, _, _, _),
            obter_rota_cache(BairroOrigem, BairroA, CacheRotas, _, _))
    ->  Motivo = bloqueio_total_vias
    ;   \+ (abrigo_atende_perfil(Fam, A),
            abrigo(A, BairroA, _, _, _),
            obter_rota_cache(BairroOrigem, BairroA, CacheRotas, _, Dist),
            dentro_limite_deslocamento(Fam, Dist))
    ->  Motivo = distancia_excede_limite_seguro
    ;   \+ abrigo_compativel(Fam, _, VagasAtuais)
    ->  Motivo = sem_vagas_disponiveis
    ;   Motivo = vias_bloqueadas_para_abrigos_com_vaga
    ).

% explicar_abrigos_descartados(+FamiliaId, +AbrigoEscolhido, +CacheRotas, +VagasFinais, -Descartados)
% Lista todos os abrigos nao escolhidos para a familia e o motivo exato do descarte.
explicar_abrigos_descartados(FamiliaId, AbrigoEscolhido, CacheRotas, VagasFinais, Descartados) :-
    findall(descartado(AId, Motivo), (
        abrigo(AId, _, _, _, _),
        AId \= AbrigoEscolhido,
        motivo_descarte_abrigo(FamiliaId, AId, CacheRotas, VagasFinais, Motivo)
    ), Descartados).

motivo_descarte_abrigo(FamiliaId, AbrigoId, CacheRotas, VagasFinais, Motivo) :-
    familia(FamiliaId, _, BairroOrigem, NumPessoas, _, _, TemPcD, TemPet),
    abrigo(AbrigoId, BairroAbrigo, _, AcessivelPcD, AceitaPets),
    (   \+ compativel_pcd(TemPcD, AcessivelPcD)
    ->  Motivo = sem_acessibilidade_pcd
    ;   \+ compativel_pet(TemPet, AceitaPets)
    ->  Motivo = nao_aceita_pets
    ;   \+ obter_rota_cache(BairroOrigem, BairroAbrigo, CacheRotas, _, _)
    ->  Motivo = sem_rota_segura
    ;   obter_rota_cache(BairroOrigem, BairroAbrigo, CacheRotas, _, Dist),
        \+ dentro_limite_deslocamento(FamiliaId, Dist)
    ->  Motivo = excede_limite_distancia
    ;   member(vagas(AbrigoId, Disp), VagasFinais),
        Disp < NumPessoas
    ->  Motivo = lotado_ou_vagas_insuficientes
    ;   Motivo = maior_distancia_ou_otimizacao_global
    ).

/* ============================================================================
   10. PONTOS DE ENTRADA DE PLANEJAMENTO E COMPARACAO DE METODOS
   ============================================================================ */

gerar_plano_evacuacao(Metodo, TipoVeiculo, Alocacoes, NaoAlocadas, VagasFinais) :-
    familias_priorizadas(Familias),
    precalcular_rotas(TipoVeiculo, CacheRotas),
    (   Metodo == clpfd
    ->  planejar_clpfd(Familias, CacheRotas, Alocacoes, NaoAlocadas, VagasFinais)
    ;   planejar_guloso(Familias, TipoVeiculo, CacheRotas, Alocacoes, NaoAlocadas, VagasFinais)
    ).

% Assinaturas classicas mantidas para compatibilidade com consultas diretas:
gerar_plano_evacuacao(Alocacoes, NaoAlocadas, VagasFinais) :-
    gerar_plano_evacuacao(guloso, carro_comum, Alocacoes, NaoAlocadas, VagasFinais).

gerar_plano_evacuacao(plano(Alocacoes, NaoAlocadas, VagasFinais)) :-
    gerar_plano_evacuacao(guloso, carro_comum, Alocacoes, NaoAlocadas, VagasFinais).

plano_evacuacao(ListaFamilias, plano(Alocacoes, NaoAlocadas, VagasFinais)) :-
    precalcular_rotas(carro_comum, CacheRotas),
    planejar_guloso(ListaFamilias, carro_comum, CacheRotas, Alocacoes, NaoAlocadas, VagasFinais).

% metricas_plano(+Alocacoes, -QtdAlocadas, -PrioridadeTotal, -DistanciaTotal)
metricas_plano([], 0, 0, 0).
metricas_plano([alocacao(FId, _, _, Dist)|T], Qtd, PrioTot, DistTot) :-
    metricas_plano(T, QtdR, PrioR, DistR),
    prioridade_familia(FId, Score),
    Qtd is QtdR + 1,
    PrioTot is PrioR + Score,
    DistTot is DistR + Dist.

% comparar_metodos/0 - Compara Guloso+Backtracking vs CLP(FD) no terminal.
comparar_metodos :-
    comparar_metodos(carro_comum).

comparar_metodos(TipoVeiculo) :-
    get_time(T0),
    gerar_plano_evacuacao(guloso, TipoVeiculo, AlocsG, _, _),
    get_time(T1),
    TempoGMs is (T1 - T0) * 1000,
    metricas_plano(AlocsG, QtdG, PrioG, DistG),

    get_time(T2),
    gerar_plano_evacuacao(clpfd, TipoVeiculo, AlocsC, _, _),
    get_time(T3),
    TempoCMs is (T3 - T2) * 1000,
    metricas_plano(AlocsC, QtdC, PrioC, DistC),

    nl,
    format('=== COMPARACAO DE METODOS (Veiculo: ~w) ===~n', [TipoVeiculo]),
    format('  Guloso + Backtracking : ~w familias | Prio: ~w | Dist: ~w km | Tempo: ~2f ms~n',
           [QtdG, PrioG, DistG, TempoGMs]),
    format('  Otimo Global (CLPFD)  : ~w familias | Prio: ~w | Dist: ~w km | Tempo: ~2f ms~n',
           [QtdC, PrioC, DistC, TempoCMs]).

/* ============================================================================
   10B. VERIFICADOR INDEPENDENTE (plano_valido), DEFICIT E TABELA DE CENARIOS
   ============================================================================ */

% plano_valido(+Alocacoes) / plano_valido(+Alocacoes, +TipoVeiculo)
% Auditor independente que prova que um plano respeita todas as restricoes:
%   1) Nenhuma familia duplicada.
%   2) Cada alocacao atende perfil (PcD/Pet), limite de distancia e rota real no grafo.
%   3) Nenhum abrigo ultrapassa sua capacidade disponivel.
plano_valido(Alocacoes) :-
    plano_valido(Alocacoes, carro_comum).

plano_valido(Alocacoes, TipoVeiculo) :-
    sem_familias_duplicadas(Alocacoes, []),
    validar_alocacoes_individuais(Alocacoes, TipoVeiculo),
    findall(AId, abrigo(AId, _, _, _, _), Abrigos),
    validar_capacidades_abrigos(Abrigos, Alocacoes).

sem_familias_duplicadas([], _).
sem_familias_duplicadas([alocacao(FId, _, _, _)|T], Vistas) :-
    \+ member(FId, Vistas),
    sem_familias_duplicadas(T, [FId|Vistas]).

validar_alocacoes_individuais([], _).
validar_alocacoes_individuais([alocacao(FId, AId, Rota, Dist)|T], TipoVeiculo) :-
    familia(FId, _, BairroOrig, _, _, _, _, _),
    abrigo(AId, BairroDest, _, _, _),
    abrigo_atende_perfil(FId, AId),
    dentro_limite_deslocamento(FId, Dist),
    rota_valida_no_grafo(Rota, BairroOrig, BairroDest, TipoVeiculo, Dist),
    validar_alocacoes_individuais(T, TipoVeiculo).

rota_valida_no_grafo([Unico], Unico, Unico, _, 0) :- !.
rota_valida_no_grafo([BairroOrig|Resto], BairroOrig, BairroDest, TipoVeiculo, DistTotal) :-
    Resto \= [],
    rota_trechos_validos(BairroOrig, Resto, [BairroOrig], BairroDest, TipoVeiculo, 0, DistTotal).

rota_trechos_validos(Atual, [], _, Atual, _, DistAcum, DistAcum).
rota_trechos_validos(Atual, [Prox|Resto], Visitados, Destino, TipoVeiculo, DistAcum, DistFinal) :-
    via_transitavel(Atual, Prox, TipoVeiculo, CustoTrecho),
    \+ member(Prox, Visitados),
    NovaDist is DistAcum + CustoTrecho,
    rota_trechos_validos(Prox, Resto, [Prox|Visitados], Destino, TipoVeiculo, NovaDist, DistFinal).

validar_capacidades_abrigos([], _).
validar_capacidades_abrigos([AId|Resto], Alocacoes) :-
    abrigo(AId, _, CapTotal, _, _),
    ocupacao_atual(AId, OcupInit),
    VagasDisp is max(0, CapTotal - OcupInit),
    somar_pessoas_no_abrigo(Alocacoes, AId, Soma),
    Soma =< VagasDisp,
    validar_capacidades_abrigos(Resto, Alocacoes).

somar_pessoas_no_abrigo([], _, 0).
somar_pessoas_no_abrigo([alocacao(FId, AId, _, _)|T], AId, Total) :- !,
    somar_pessoas_no_abrigo(T, AId, Resto),
    familia(FId, _, _, Pessoas, _, _, _, _),
    Total is Resto + Pessoas.
somar_pessoas_no_abrigo([_|T], AId, Total) :-
    somar_pessoas_no_abrigo(T, AId, Total).

% calcular_deficit_vagas(+NaoAlocadas, -DeficitTermo)
% Contabiliza quantas pessoas ficaram sem abrigo e qual tipo de vaga faltou.
calcular_deficit_vagas([], deficit(0, 0, 0, 0, 0, 0)).
calcular_deficit_vagas([nao_alocada(FId, Motivo)|Resto],
                       deficit(Tot, PorVaga, PcDOut, PetOut, GeralOut, BloqOut)) :-
    calcular_deficit_vagas(Resto, deficit(TotR, PorVagaR, PcDR, PetR, GeralR, BloqR)),
    familia(FId, _, _, Pessoas, _, _, TemPcD, TemPet),
    Tot is TotR + Pessoas,
    (   Motivo == sem_vagas_disponiveis
    ->  PorVaga is PorVagaR + Pessoas,
        BloqOut = BloqR,
        (TemPcD == sim -> PcDOut is PcDR + Pessoas ; PcDOut = PcDR),
        (TemPet == sim -> PetOut is PetR + Pessoas ; PetOut = PetR),
        ((TemPcD == nao, TemPet == nao) -> GeralOut is GeralR + Pessoas ; GeralOut = GeralR)
    ;   PorVaga = PorVagaR,
        PcDOut = PcDR,
        PetOut = PetR,
        GeralOut = GeralR,
        BloqOut is BloqR + Pessoas
    ).

% comparar_cenarios/0 - Gera tabela comparativa entre os 4 cenarios El Nino.
comparar_cenarios :-
    findall(via(O, D, Dist, S), via(O, D, Dist, S), ViasOriginais),
    nl,
    write('==============================================================================='), nl,
    write('  TABELA COMPARATIVA DE CENARIOS EL NINO (Alocadas, Sem Abrigo e Distancia)   '), nl,
    write('==============================================================================='), nl,
    write('  Cenario  | Chuva | Veiculo     | Metodo | Aloc. | Sem Abrigo | Dist. (km)  '), nl,
    write('  ---------|-------|-------------|--------|-------|------------|-------------'), nl,
    forall(cenario_el_nino(Nome, Chuva), (
        aplicar_cenario_nomeado(Nome),
        forall(member(V, [carro_comum, viatura_4x4]), (
            forall(member(M, [guloso, clpfd]), (
                gerar_plano_evacuacao(M, V, Alocs, NaoAlocs, _),
                metricas_plano(Alocs, QtdAloc, _, DistTot),
                length(NaoAlocs, QtdNao),
                format('  ~|~w~t~8+ | ~|~t~w~5+ | ~|~w~t~11+ | ~|~w~t~6+ | ~|~t~w~5+ | ~|~t~w~10+ | ~|~t~w~11+~n',
                       [Nome, Chuva, V, M, QtdAloc, QtdNao, DistTot])
            ))
        ))
    )),
    write('==============================================================================='), nl,
    retractall(via(_, _, _, _)),
    forall(member(ViaFato, ViasOriginais), assertz(ViaFato)).

/* ============================================================================
   11. DEMONSTRACAO EM TERMINAL (EXECUCAO INTERATIVA NO SWI-PROLOG)
   ============================================================================ */

executar_simulacao :-
    executar_simulacao(guloso, carro_comum).

executar_simulacao(Metodo, TipoVeiculo) :-
    nl,
    write('===================================================================='), nl,
    format('  DEFESA CIVIL - SIMULACAO (~w | veiculo: ~w)~n', [Metodo, TipoVeiculo]),
    write('===================================================================='), nl,
    familias_priorizadas(Ordenadas),
    write('1. FILA DE PRIORIDADE PARA RESGATE:'), nl,
    imprimir_prioridades(Ordenadas), nl,
    precalcular_rotas(TipoVeiculo, CacheRotas),
    gerar_plano_evacuacao(Metodo, TipoVeiculo, Alocacoes, NaoAlocadas, VagasFinais),
    write('2. ALOCACOES, ROTAS E ABRIGOS DESCARTADOS:'), nl,
    imprimir_alocacoes(Alocacoes, CacheRotas, VagasFinais), nl,
    write('3. FAMILIAS NAO ALOCADAS E DEFICIT DE VAGAS:'), nl,
    imprimir_nao_alocadas(NaoAlocadas, CacheRotas, VagasFinais),
    calcular_deficit_vagas(NaoAlocadas, deficit(TotSem, PorVaga, VPcD, VPet, VGeral, Bloq)),
    format('   Resumo do deficit: ~w pessoas sem abrigo (~w por falta de vaga: ~w gerais, ~w PcD, ~w Pet | ~w por bloqueio/distancia)~n~n',
           [TotSem, PorVaga, VGeral, VPcD, VPet, Bloq]),
    write('4. SITUACAO FINAL DOS ABRIGOS:'), nl,
    imprimir_vagas(VagasFinais), nl,
    (   plano_valido(Alocacoes, TipoVeiculo)
    ->  write('5. AUDITORIA INDEPENDENTE (plano_valido/2): PLANO VALIDO!'), nl
    ;   write('5. AUDITORIA INDEPENDENTE (plano_valido/2): FALHA NA VALIDACAO!'), nl
    ),
    comparar_metodos(TipoVeiculo),
    write('===================================================================='), nl.

imprimir_prioridades([]).
imprimir_prioridades([Id|T]) :-
    familia(Id, Nome, Bairro, Pessoas, Idoso, Crianca, PcD, Pet),
    prioridade_familia(Id, Score),
    format('   - [~w] ~w | Score: ~w | Bairro: ~w | Pessoas: ~w | PcD: ~w | Idoso: ~w | Crianca: ~w | Pet: ~w~n',
           [Id, Nome, Score, Bairro, Pessoas, PcD, Idoso, Crianca, Pet]),
    imprimir_prioridades(T).

imprimir_alocacoes([], _, _) :-
    write('   (Nenhuma alocacao realizada)'), nl.
imprimir_alocacoes([alocacao(FId, AId, Rota, Dist)|T], CacheRotas, VagasFinais) :-
    familia(FId, Nome, _, Pessoas, _, _, _, _),
    nome_abrigo(AId, NomeAbrigo),
    format('   - ~w (~w, ~w p.) -> ~w [~w] | Rota: ~w (~w km efetivos)~n',
           [FId, Nome, Pessoas, AId, NomeAbrigo, Rota, Dist]),
    explicar_abrigos_descartados(FId, AId, CacheRotas, VagasFinais, Descartados),
    format('     Descartados: ~w~n', [Descartados]),
    (   T == [] -> true ; imprimir_alocacoes(T, CacheRotas, VagasFinais) ).

imprimir_nao_alocadas([], _, _) :-
    write('   (Todas as familias foram alocadas com sucesso!)'), nl.
imprimir_nao_alocadas([nao_alocada(FId, Motivo)|T], CacheRotas, VagasFinais) :-
    familia(FId, Nome, Bairro, Pessoas, _, _, _, _),
    format('   - [ALERTA] ~w (~w, ~w p., origem: ~w) -> Motivo: ~w~n',
           [FId, Nome, Pessoas, Bairro, Motivo]),
    explicar_abrigos_descartados(FId, nenhum, CacheRotas, VagasFinais, Descartados),
    format('     Motivo por abrigo: ~w~n', [Descartados]),
    (   T == [] -> true ; imprimir_nao_alocadas(T, CacheRotas, VagasFinais) ).

imprimir_vagas([]).
imprimir_vagas([vagas(AId, Restantes)|T]) :-
    abrigo(AId, Bairro, CapTotal, PcD, Pet),
    nome_abrigo(AId, NomeAbrigo),
    Ocupadas is CapTotal - Restantes,
    format('   - ~w (~w, ~w): ~w/~w ocupadas | ~w vagas restantes (PcD: ~w, Pets: ~w)~n',
           [AId, NomeAbrigo, Bairro, Ocupadas, CapTotal, Restantes, PcD, Pet]),
    imprimir_vagas(T).

/* ============================================================================
   12. CAMADA DE COMUNICACAO JSON PARA INTERFACE PYTHON (library(http/json))
   ============================================================================ */

para_atom(V, V) :- atom(V), !.
para_atom(V, A) :- atom_string(A, V).

executar_comando_json :-
    set_stream(user_input, encoding(utf8)),
    set_stream(current_output, encoding(utf8)),
    json_read_dict(user_input, Req, [value_string_as(atom)]),
    (   get_dict(cenario, Req, CenarioBruto)
    ->  para_atom(CenarioBruto, CenarioNome),
        aplicar_cenario_nomeado(CenarioNome)
    ;   get_dict(chuva_mm, Req, ChuvaMm)
    ->  aplicar_cenario_el_nino(ChuvaMm)
    ;   true
    ),
    (   get_dict(vias, Req, ViasJson)
    ->  converter_vias_json(ViasJson, ViasTermos),
        aplicar_atualizacoes_vias(ViasTermos)
    ;   true
    ),
    para_atom(Req.acao, Acao),
    processar_acao_json(Acao, Req, Resposta),
    json_write_dict(current_output, Resposta, [width(0)]),
    nl,
    flush_output.

converter_vias_json([], []).
converter_vias_json([V|T], [via_status(O, D, S)|T2]) :-
    para_atom(V.origem, O),
    para_atom(V.destino, D),
    para_atom(V.status, S),
    converter_vias_json(T, T2).

obter_param_atom(Req, Chave, Padrao, Valor) :-
    (   get_dict(Chave, Req, Bruto)
    ->  para_atom(Bruto, Valor)
    ;   Valor = Padrao
    ).

processar_acao_json(estado_e_plano, Req, Resp) :- !,
    obter_param_atom(Req, metodo, guloso, Metodo),
    obter_param_atom(Req, veiculo, carro_comum, TipoVeiculo),
    construir_resposta_completa(Metodo, TipoVeiculo, Resp).

processar_acao_json(consultar_rota, Req, Resp) :- !,
    para_atom(Req.origem, Origem),
    para_atom(Req.destino, Destino),
    obter_param_atom(Req, veiculo, carro_comum, TipoVeiculo),
    (   melhor_rota_segura_veiculo(Origem, Destino, TipoVeiculo, Caminho, Dist)
    ->  Resp = _{ok: true, encontrada: true, caminho: Caminho, distancia: Dist}
    ;   Resp = _{ok: true, encontrada: false, caminho: [], distancia: 0,
                 mensagem: 'Nenhuma rota segura disponivel com o status atual das vias e veiculo.'}
    ).

processar_acao_json(Acao, _, _{ok: false, erro: Msg}) :-
    format(atom(Msg), 'Acao desconhecida: ~w', [Acao]).

construir_resposta_completa(Metodo, TipoVeiculo, Resp) :-
    findall(_{id: Id, nome: Nome}, bairro(Id, Nome), Bairros),
    findall(_{origem: O, destino: D, distancia: Dist, status: S},
            via(O, D, Dist, S), Vias),
    findall(_{nome: NomeCen, chuva_mm: ChuvaCen},
            cenario_el_nino(NomeCen, ChuvaCen), CenariosJson),
    precalcular_rotas(TipoVeiculo, CacheRotas),
    gerar_plano_evacuacao(Metodo, TipoVeiculo, Alocacoes, NaoAlocadas, VagasFinais),
    metricas_plano(Alocacoes, QtdAloc, PrioTot, DistTot),
    (   plano_valido(Alocacoes, TipoVeiculo)
    ->  PlanoValido = true
    ;   PlanoValido = false
    ),
    calcular_deficit_vagas(NaoAlocadas, deficit(TotSem, PorVaga, VPcD, VPet, VGeral, Bloq)),
    familias_priorizadas(FamiliasOrd),
    serializar_familias(FamiliasOrd, Alocacoes, NaoAlocadas, CacheRotas, VagasFinais, FamiliasJson),
    serializar_abrigos(VagasFinais, Alocacoes, AbrigosJson),
    chuva_padrao_el_nino(ChuvaPadrao),
    Resp = _{
        ok: true,
        metodo: Metodo,
        veiculo: TipoVeiculo,
        chuva_padrao_mm: ChuvaPadrao,
        plano_valido: PlanoValido,
        cenarios: CenariosJson,
        metricas: _{alocadas: QtdAloc, prioridade_total: PrioTot, distancia_total: DistTot},
        deficit: _{
            total_pessoas: TotSem,
            por_falta_de_vaga: PorVaga,
            pcd: VPcD,
            pet: VPet,
            geral: VGeral,
            por_bloqueio: Bloq
        },
        bairros: Bairros,
        vias: Vias,
        familias: FamiliasJson,
        abrigos: AbrigosJson
    }.

serializar_familias([], _, _, _, _, []).
serializar_familias([FId|T], Alocs, NaoAlocs, CacheRotas, VagasFinais, [Dict|T2]) :-
    familia(FId, Nome, Bairro, Pessoas, Idoso, Crianca, PcD, Pet),
    prioridade_familia(FId, Score),
    (   member(alocacao(FId, AId, Rota, Dist), Alocs)
    ->  nome_abrigo(AId, NomeAbrigo),
        Alocada = true,
        AbrigoId = AId,
        AbrigoNome = NomeAbrigo,
        RotaOut = Rota,
        DistOut = Dist,
        MotivoOut = '',
        explicar_abrigos_descartados(FId, AId, CacheRotas, VagasFinais, Descartados)
    ;   member(nao_alocada(FId, Motivo), NaoAlocs)
    ->  Alocada = false,
        AbrigoId = '',
        AbrigoNome = 'SEM ABRIGO',
        RotaOut = [],
        DistOut = 0,
        MotivoOut = Motivo,
        explicar_abrigos_descartados(FId, nenhum, CacheRotas, VagasFinais, Descartados)
    ),
    serializar_descartados(Descartados, DescartadosJson),
    Dict = _{
        id: FId,
        nome: Nome,
        bairro_origem: Bairro,
        pessoas: Pessoas,
        idoso: Idoso,
        crianca: Crianca,
        pcd: PcD,
        pet: Pet,
        prioridade: Score,
        alocada: Alocada,
        abrigo_id: AbrigoId,
        abrigo_nome: AbrigoNome,
        rota: RotaOut,
        distancia: DistOut,
        motivo: MotivoOut,
        abrigos_descartados: DescartadosJson
    },
    serializar_familias(T, Alocs, NaoAlocs, CacheRotas, VagasFinais, T2).

serializar_descartados([], []).
serializar_descartados([descartado(AId, Motivo)|T], [_{abrigo: AId, nome: NomeAbrigo, motivo: Motivo}|T2]) :-
    nome_abrigo(AId, NomeAbrigo),
    serializar_descartados(T, T2).

serializar_abrigos([], _, []).
serializar_abrigos([vagas(AId, Restantes)|T], Alocs, [Dict|T2]) :-
    abrigo(AId, Bairro, CapTotal, PcD, Pet),
    nome_abrigo(AId, NomeAbrigo),
    ocupacao_atual(AId, OcupInit),
    OcupTotal is CapTotal - Restantes,
    findall(FId, member(alocacao(FId, AId, _, _), Alocs), FamiliasAlocadas),
    Dict = _{
        id: AId,
        nome: NomeAbrigo,
        bairro: Bairro,
        capacidade_total: CapTotal,
        ocupacao_inicial: OcupInit,
        ocupacao_final: OcupTotal,
        vagas_restantes: Restantes,
        acessivel_pcd: PcD,
        aceita_pets: Pet,
        familias_alocadas: FamiliasAlocadas
    },
    serializar_abrigos(T, Alocs, T2).
