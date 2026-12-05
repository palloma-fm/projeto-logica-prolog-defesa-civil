:- encoding(utf8).
/* ============================================================================
   TESTES AUTOMATIZADOS (plunit) E EXPERIMENTO DE DESEMPENHO
   Arquivo: testes_e_experimentos.pl
   ============================================================================
   Como executar no SWI-Prolog:
     ?- [testes_e_experimentos].
     ?- run_tests.             % Roda todos os casos de teste e casos limite
     ?- executar_benchmark.   % Gera tabela comparativa de desempenho (ms)
     ?- rodar_tudo.            % Executa testes + benchmark em sequencia
   ============================================================================ */

:- ensure_loaded(defesa_civil).
:- use_module(library(plunit)).

/* ----------------------------------------------------------------------------
   Utilitarios para salvar e restaurar o estado dinamico entre testes
   ---------------------------------------------------------------------------- */
salvar_estado(estado(Vias, Ocups, Fams)) :-
    findall(via(O, D, Dist, S), via(O, D, Dist, S), Vias),
    findall(ocupacao_atual(A, N), ocupacao_atual(A, N), Ocups),
    findall(familia(Id, Nome, B, P, Idoso, Cri, PcD, Pet),
            familia(Id, Nome, B, P, Idoso, Cri, PcD, Pet), Fams).

restaurar_estado(estado(Vias, Ocups, Fams)) :-
    retractall(via(_, _, _, _)),
    forall(member(V, Vias), assertz(V)),
    retractall(ocupacao_atual(_, _)),
    forall(member(O, Ocups), assertz(O)),
    retractall(familia(_, _, _, _, _, _, _, _)),
    forall(member(F, Fams), assertz(F)).

bloquear_todas_as_vias :-
    findall(via(O, D, Dist, _), via(O, D, Dist, _), Vias),
    forall(member(via(O, D, _, _), Vias), atualizar_via(O, D, bloqueada)).

lotar_todos_os_abrigos :-
    findall(abrigo(AId, Cap), abrigo(AId, _, Cap, _, _), Abrigos),
    retractall(ocupacao_atual(_, _)),
    forall(member(abrigo(AId, Cap), Abrigos), assertz(ocupacao_atual(AId, Cap))).

/* ----------------------------------------------------------------------------
   Suite de Testes Unitarios e Casos de Estudo (plunit)
   ---------------------------------------------------------------------------- */

:- begin_tests(defesa_civil).

test(prioridade_e_ordenacao) :-
    prioridade_familia(f1, ScoreF1),
    prioridade_familia(f7, ScoreF7),
    assertion(ScoreF1 =:= 120),
    assertion(ScoreF7 =:= 20),
    familias_priorizadas(Ord),
    assertion(Ord == [f1, f2, f5, f4, f3, f6, f7]).

test(rota_segura_evita_vias_bloqueadas_e_alagadas) :-
    melhor_rota_segura(porto, bairro_alto, Caminho, Dist),
    assertion(Caminho == [porto, zona_sul, vila_nova, bairro_alto]),
    assertion(Dist =:= 13).

test(viatura_4x4_atravessa_via_alagada_com_penalidade, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    atualizar_via(porto, centro, alagada),
    % Carro comum desvia da via alagada (nao faz rota direta [porto, centro])
    melhor_rota_segura_veiculo(porto, centro, carro_comum, CamComum, _),
    assertion(CamComum \== [porto, centro]),
    % Viatura 4x4 atravessa direto a via alagada com penalidade 2x
    melhor_rota_segura_veiculo(porto, centro, viatura_4x4, Cam4x4, Custo),
    assertion(Cam4x4 == [porto, centro]),
    assertion(Custo =:= 4).

test(via_bloqueada_isola_bairro, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    atualizar_via(porto, zona_sul, bloqueada),
    gerar_plano_evacuacao(guloso, carro_comum, _, NaoAlocadas, _),
    assertion(member(nao_alocada(f2, bloqueio_total_vias), NaoAlocadas)),
    assertion(member(nao_alocada(f5, bloqueio_total_vias), NaoAlocadas)).

test(familia_pcd_sem_abrigo_acessivel_e_explicacao) :-
    VagasSimuladas = [vagas(abrigo_parque, 0), vagas(abrigo_ginasio, 0), vagas(abrigo_escola, 5), vagas(abrigo_igreja, 4)],
    precalcular_rotas(carro_comum, Cache),
    explicar_abrigos_descartados(f1, nenhum, Cache, VagasSimuladas, Descartados),
    assertion(member(descartado(abrigo_escola, sem_acessibilidade_pcd), Descartados)),
    assertion(member(descartado(abrigo_parque, lotado_ou_vagas_insuficientes), Descartados)).

test(backtracking_preserva_vagas_para_familias_com_pets) :-
    gerar_plano_evacuacao(guloso, carro_comum, Alocs, NaoAlocadas, _),
    % f1..f6 cabem todas quando o backtracking realoca f2 e f4
    assertion(member(alocacao(f1, _, _, _), Alocs)),
    assertion(member(alocacao(f3, _, _, _), Alocs)),
    assertion(member(alocacao(f6, _, _, _), Alocs)),
    assertion(NaoAlocadas == [nao_alocada(f7, sem_vagas_disponiveis)]).

test(comparacao_guloso_e_clpfd_mesmo_cenario) :-
    gerar_plano_evacuacao(guloso, carro_comum, AlocsG, _, _),
    gerar_plano_evacuacao(clpfd, carro_comum, AlocsC, _, _),
    metricas_plano(AlocsG, QtdG, PrioG, DistG),
    metricas_plano(AlocsC, QtdC, PrioC, DistC),
    assertion(QtdC >= QtdG),
    assertion(PrioC >= PrioG),
    assertion(DistC =< DistG).

test(caso_limite_todas_vias_bloqueadas, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    bloquear_todas_as_vias,
    gerar_plano_evacuacao(clpfd, carro_comum, Alocs, NaoAlocadas, _),
    % Apenas f3 (vila_nova -> abrigo_escola) e f6 (zona_sul -> abrigo_igreja? nao, f6 tem pet!)
    % Logo f3 consegue abrigo no proprio bairro (0 km) e f1/f2/f4/f5/f6/f7 ficam isoladas
    assertion(Alocs == [alocacao(f3, abrigo_escola, [vila_nova], 0)]),
    assertion(member(nao_alocada(f1, bloqueio_total_vias), NaoAlocadas)),
    assertion(member(nao_alocada(f2, bloqueio_total_vias), NaoAlocadas)).

test(caso_limite_nenhuma_vaga_disponivel, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    lotar_todos_os_abrigos,
    gerar_plano_evacuacao(clpfd, carro_comum, Alocs, NaoAlocadas, _),
    assertion(Alocs == []),
    length(NaoAlocadas, QtdNao),
    assertion(QtdNao =:= 7),
    forall(member(nao_alocada(_, Motivo), NaoAlocadas),
           assertion(Motivo == sem_vagas_disponiveis)).

test(cenario_el_nino_infere_alagamento_por_chuva, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    % Chuva moderada (60mm -> agua 2.4m < 3m): nenhuma via alaga ou desliza
    aplicar_cenario_el_nino(60),
    assertion(via(porto, centro, 2, livre)),
    assertion(via(centro, bairro_alto, 5, livre)),
    % Chuva severa (160mm -> agua 6.4m > centro 6m): centro tambem alaga e encosta bloqueia
    aplicar_cenario_el_nino(160),
    assertion(via(centro, vila_nova, 3, alagada)),
    assertion(via(centro, bairro_alto, 5, bloqueada)),
    assertion(via(porto, zona_sul, 4, livre)).

test(cenarios_nomeados_el_nino, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    aplicar_cenario_nomeado(normal),
    assertion(via(porto, centro, 2, livre)),
    aplicar_cenario_nomeado(extremo),
    assertion(via(porto, zona_sul, 4, alagada)).

test(verificador_independente_plano_valido) :-
    gerar_plano_evacuacao(guloso, carro_comum, AlocsG, _, _),
    gerar_plano_evacuacao(clpfd, viatura_4x4, AlocsC, _, _),
    assertion(plano_valido(AlocsG, carro_comum)),
    assertion(plano_valido(AlocsC, viatura_4x4)),
    % Plano invalido (f1 precisa de PcD e Pet, mas abrigo_igreja nao tem nenhum) deve falhar
    assertion(\+ plano_valido([alocacao(f1, abrigo_igreja, [centro, vila_nova, zona_sul], 8)], carro_comum)).

test(calculo_deficit_vagas, [
    setup(salvar_estado(E)),
    cleanup(restaurar_estado(E))
]) :-
    gerar_plano_evacuacao(guloso, carro_comum, _, NaoAlocs, _),
    calcular_deficit_vagas(NaoAlocs, deficit(Tot, PorVaga, PcD, Pet, Geral, Bloq)),
    assertion(Tot =:= 4),
    assertion(PorVaga =:= 4),
    assertion(Geral =:= 4),
    assertion(PcD =:= 0),
    assertion(Pet =:= 0),
    assertion(Bloq =:= 0).

:- end_tests(defesa_civil).

/* ----------------------------------------------------------------------------
   Experimento de Desempenho (escalabilidade + efeito do cache de rotas)
   ---------------------------------------------------------------------------- */

executar_benchmark :-
    salvar_estado(EstadoOriginal),
    nl,
    write('==========================================================================='), nl,
    write('  EXPERIMENTO DE DESEMPENHO: GULOSO (S/ CACHE vs C/ CACHE) vs CLP(FD)      '), nl,
    write('==========================================================================='), nl,
    write('  Familias | Guloso s/Cache (ms) | Guloso c/Cache (ms) | CLP(FD) (ms)     '), nl,
    write('  ---------|---------------------|---------------------|------------------'), nl,
    forall(member(N, [5, 8, 12, 16]), (
        preparar_cenario_sintetico(N),
        medir_guloso_sem_cache(TempoSemCache),
        medir_guloso_com_cache(TempoComCache),
        medir_clpfd(TempoClpfd),
        format('  ~|~t~w~8+ | ~|~t~2f~19+ | ~|~t~2f~19+ | ~|~t~2f~16+~n',
               [N, TempoSemCache, TempoComCache, TempoClpfd]),
        restaurar_estado(EstadoOriginal)
    )),
    write('==========================================================================='), nl.

preparar_cenario_sintetico(N) :-
    retractall(familia(_, _, _, _, _, _, _, _)),
    retractall(ocupacao_atual(_, _)),
    % Ajusta capacidade para comportar ate N familias sem esgotar vagas cedo demais
    CapExtra is N * 4,
    forall(abrigo(AId, _, _, _, _), assertz(ocupacao_atual(AId, -CapExtra))),
    gerar_familias_sinteticas(1, N).

gerar_familias_sinteticas(I, Max) :- I > Max, !.
gerar_familias_sinteticas(I, Max) :-
    atom_concat(fs, I, FId),
    Bairros = [centro, porto, zona_sul, vila_nova],
    IdxB is ((I - 1) mod 4),
    nth0(IdxB, Bairros, Bairro),
    Pessoas is 2 + (I mod 4),
    (0 =:= I mod 2 -> Idoso = sim ; Idoso = nao),
    (0 =:= I mod 3 -> Cri = sim ; Cri = nao),
    (0 =:= I mod 4 -> PcD = sim ; PcD = nao),
    (0 =:= I mod 5 -> Pet = sim ; Pet = nao),
    assertz(familia(FId, FId, Bairro, Pessoas, Idoso, Cri, PcD, Pet)),
    Prox is I + 1,
    gerar_familias_sinteticas(Prox, Max).

medir_guloso_sem_cache(TempoMs) :-
    familias_priorizadas(Fams),
    vagas_iniciais(Vagas),
    get_time(T0),
    (   alocar_todas_sem_cache(Fams, carro_comum, Vagas, _, _) -> true ; true ),
    get_time(T1),
    TempoMs is (T1 - T0) * 1000.

medir_guloso_com_cache(TempoMs) :-
    familias_priorizadas(Fams),
    get_time(T0),
    precalcular_rotas(carro_comum, Cache),
    planejar_guloso(Fams, carro_comum, Cache, _, _, _),
    get_time(T1),
    TempoMs is (T1 - T0) * 1000.

medir_clpfd(TempoMs) :-
    get_time(T0),
    gerar_plano_evacuacao(clpfd, carro_comum, _, _, _),
    get_time(T1),
    TempoMs is (T1 - T0) * 1000.

rodar_tudo :-
    run_tests,
    comparar_cenarios,
    executar_benchmark.
