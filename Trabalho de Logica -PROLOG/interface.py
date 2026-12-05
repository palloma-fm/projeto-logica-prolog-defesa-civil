

"""
Interface Gráfica em Tkinter para o Sistema de Apoio à Decisão da Defesa Civil.

Arquitetura estritamente desacoplada:
  - Camada Visual (este arquivo): apenas exibe dados, captura alterações de
    cenário feitas pelo usuário e envia consultas em JSON ao SWI-Prolog.
  - Camada Lógica (defesa_civil.pl): único motor de inferência da aplicação
    (cenário El Niño, prioridades, rotas por veículo, restrições, backtracking e CLP(FD)).
"""
''
from __future__ import annotations

import json
import os
import shutil
import subprocess
import time
import tkinter as tk
from tkinter import messagebox, ttk


APP_DIR = os.path.dirname(os.path.abspath(__file__))
PROLOG_FILE = os.path.join(APP_DIR, "defesa_civil.pl")

# Coordenadas puramente visuais (x, y) para renderizar os nós no Canvas.
COORDENADAS_MAPA = {
    "porto": (70, 230),
    "centro": (135, 85),
    "zona_sul": (245, 250),
    "vila_nova": (290, 132),
    "bairro_alto": (420, 58),
    "parque_verde": (455, 215),
}

CORES_STATUS_VIA = {
    "livre": "#16A34A",
    "alagada": "#2563EB",
    "bloqueada": "#DC2626",
}

ROTULOS_MOTIVO = {
    "sem_vagas_disponiveis": "Sem vagas disponíveis nos abrigos compatíveis",
    "bloqueio_total_vias": "Bloqueio total de vias até abrigos compatíveis",
    "perfil_incompativel": "Nenhum abrigo atende ao perfil (PcD/Pet)",
    "vias_bloqueadas_para_abrigos_com_vaga": "Vias bloqueadas até abrigos com vaga",
    "distancia_excede_limite_seguro": "Distância excede o limite seguro (PcD/Idoso)",
}

ROTULOS_DESCARTE = {
    "sem_acessibilidade_pcd": "sem acessibilidade PcD",
    "nao_aceita_pets": "não aceita pets",
    "sem_rota_segura": "sem rota segura",
    "excede_limite_distancia": "excede limite máximo de distância",
    "lotado_ou_vagas_insuficientes": "lotado / vagas insuficientes",
    "maior_distancia_ou_otimizacao_global": "maior distância ou trocado na otimização global",
}

OPCOES_METODO = {
    "Guloso + Backtracking": "guloso",
    "Ótimo Global (CLPFD)": "clpfd",
}

OPCOES_VEICULO = {
    "Carro comum (só via livre)": "carro_comum",
    "Viatura 4x4 (alagada = 2x)": "viatura_4x4",
}


def localizar_swipl() -> str:
    """Localiza o executável do SWI-Prolog no PATH ou em pastas padrão."""
    encontrado = shutil.which("swipl")
    if encontrado:
        return encontrado

    candidatos_windows = [
        r"C:\Program Files\swipl\bin\swipl.exe",
        r"C:\Program Files (x86)\swipl\bin\swipl.exe",
    ]
    for caminho in candidatos_windows:
        if os.path.isfile(caminho):
            return caminho

    raise FileNotFoundError(
        "Executável 'swipl' não encontrado. Instale o SWI-Prolog ou adicione-o ao PATH."
    )


def consultar_prolog(payload: dict) -> tuple[dict, float]:
    """
    Invoca o SWI-Prolog via subprocess enviando JSON por stdin e lendo JSON de stdout.
    Retorna (resposta_dict, tempo_ms).
    """
    if not os.path.isfile(PROLOG_FILE):
        raise FileNotFoundError(f"Arquivo Prolog não encontrado: {PROLOG_FILE}")

    swipl_bin = localizar_swipl()
    comando = [
        swipl_bin,
        "-q",
        "-s",
        PROLOG_FILE,
        "-g",
        "executar_comando_json",
        "-t",
        "halt",
    ]

    creation_flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    inicio = time.perf_counter()
    resultado = subprocess.run(
        comando,
        input=json.dumps(payload, ensure_ascii=False),
        capture_output=True,
        text=True,
        encoding="utf-8",
        cwd=APP_DIR,
        creationflags=creation_flags,
        timeout=15,
    )
    duracao_ms = (time.perf_counter() - inicio) * 1000.0

    if resultado.returncode != 0:
        detalhe = resultado.stderr.strip() or resultado.stdout.strip()
        raise RuntimeError(f"Erro ao executar SWI-Prolog (código {resultado.returncode}):\n{detalhe}")

    saida = resultado.stdout.strip()
    if not saida:
        raise RuntimeError("O SWI-Prolog não retornou nenhuma saída JSON.")

    linhas = [ln for ln in saida.splitlines() if ln.strip()]
    resposta = json.loads(linhas[-1])
    if not resposta.get("ok", False):
        raise RuntimeError(resposta.get("erro", "Erro desconhecido retornado pelo Prolog."))

    return resposta, duracao_ms


class DefesaCivilApp:
    """Janela principal do Sistema de Apoio à Decisão da Defesa Civil."""

    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("Defesa Civil - Apoio à Decisão (El Niño / Sul do Brasil)")
        self.root.geometry("1320x800")
        self.root.minsize(1140, 700)
        self.root.configure(bg="#F1F5F9")

        self.estado_atual: dict = {}
        self.controles_vias: list[tuple[str, str, tk.StringVar]] = []
        self.rota_destacada: list[str] = []
        self.rotulo_rota_destacada: str = ""

        self._configurar_estilos()
        self._construir_layout()
        self.carregar_cenario_inicial()

    def _configurar_estilos(self) -> None:
        style = ttk.Style()
        style.theme_use("clam")
        style.configure("Treeview", rowheight=25, font=("Segoe UI", 9))
        style.configure("Treeview.Heading", font=("Segoe UI", 9, "bold"), background="#E2E8F0")
        style.configure("TButton", font=("Segoe UI", 9, "bold"), padding=5)
        style.configure("Primary.TButton", background="#1D4ED8", foreground="white")
        style.map("Primary.TButton", background=[("active", "#1E40AF")])

    def _construir_layout(self) -> None:
        # Cabeçalho
        header = tk.Frame(self.root, bg="#0F172A", pady=10, padx=16)
        header.pack(fill=tk.X)

        tk.Label(
            header,
            text="DEFESA CIVIL — SISTEMA DE APOIO À DECISÃO (ENCHENTES EL NIÑO)",
            bg="#0F172A",
            fg="#F8FAFC",
            font=("Segoe UI", 13, "bold"),
        ).pack(side=tk.LEFT)

        self.lbl_status_motor = tk.Label(
            header,
            text="Motor SWI-Prolog: aguardando...",
            bg="#1E293B",
            fg="#93C5FD",
            font=("Segoe UI", 9, "bold"),
            padx=10,
            pady=4,
        )
        self.lbl_status_motor.pack(side=tk.RIGHT)

        # Barra 1: Método, Veículo e Métricas + Auditoria Independente
        barra_params = tk.Frame(self.root, bg="#E2E8F0", pady=5, padx=16)
        barra_params.pack(fill=tk.X)

        tk.Label(barra_params, text="Método:", bg="#E2E8F0", font=("Segoe UI", 9, "bold")).pack(side=tk.LEFT)
        self.var_metodo = tk.StringVar(value="Guloso + Backtracking")
        cmb_metodo = ttk.Combobox(
            barra_params,
            textvariable=self.var_metodo,
            values=list(OPCOES_METODO.keys()),
            state="readonly",
            width=22,
        )
        cmb_metodo.pack(side=tk.LEFT, padx=(4, 14))
        cmb_metodo.bind("<<ComboboxSelected>>", lambda _e: self.recalcular_plano())

        tk.Label(barra_params, text="Veículo:", bg="#E2E8F0", font=("Segoe UI", 9, "bold")).pack(side=tk.LEFT)
        self.var_veiculo = tk.StringVar(value="Carro comum (só via livre)")
        cmb_veiculo = ttk.Combobox(
            barra_params,
            textvariable=self.var_veiculo,
            values=list(OPCOES_VEICULO.keys()),
            state="readonly",
            width=27,
        )
        cmb_veiculo.pack(side=tk.LEFT, padx=(4, 14))
        cmb_veiculo.bind("<<ComboboxSelected>>", lambda _e: self.recalcular_plano())

        self.lbl_auditoria = tk.Label(
            barra_params,
            text="plano_valido: ...",
            bg="#DCFCE7",
            fg="#166534",
            font=("Segoe UI", 9, "bold"),
            padx=8,
            pady=2,
        )
        self.lbl_auditoria.pack(side=tk.RIGHT, padx=(8, 0))

        self.lbl_metricas = tk.Label(
            barra_params,
            text="",
            bg="#E2E8F0",
            fg="#0F172A",
            font=("Segoe UI", 9, "bold"),
        )
        self.lbl_metricas.pack(side=tk.RIGHT)

        # Barra 2: Cenários El Niño nomeados + chuva customizada + resumo de déficit
        barra_cenarios = tk.Frame(self.root, bg="#CBD5E1", pady=5, padx=16)
        barra_cenarios.pack(fill=tk.X)

        tk.Label(
            barra_cenarios, text="Cenários El Niño:", bg="#CBD5E1", font=("Segoe UI", 9, "bold")
        ).pack(side=tk.LEFT, padx=(0, 6))

        for nome_cen, rotulo_cen, mm_cen in [
            ("normal", "Normal (40mm)", 40),
            ("moderado", "Moderado (100mm)", 100),
            ("forte", "Forte (160mm)", 160),
            ("extremo", "Extremo (225mm)", 225),
        ]:
            ttk.Button(
                barra_cenarios,
                text=rotulo_cen,
                command=lambda n=nome_cen, m=mm_cen: self.aplicar_cenario_nomeado(n, m),
            ).pack(side=tk.LEFT, padx=(0, 5))

        tk.Label(
            barra_cenarios, text="| Chuva (mm):", bg="#CBD5E1", font=("Segoe UI", 9, "bold")
        ).pack(side=tk.LEFT, padx=(6, 4))
        self.var_chuva = tk.IntVar(value=120)
        spn_chuva = ttk.Spinbox(barra_cenarios, from_=0, to=300, increment=10, textvariable=self.var_chuva, width=5)
        spn_chuva.pack(side=tk.LEFT, padx=(0, 4))

        ttk.Button(
            barra_cenarios,
            text="Aplicar mm",
            command=self.aplicar_chuva_el_nino,
        ).pack(side=tk.LEFT, padx=(0, 10))

        self.lbl_deficit = tk.Label(
            barra_cenarios,
            text="",
            bg="#CBD5E1",
            fg="#7F1D1D",
            font=("Segoe UI", 9, "bold"),
        )
        self.lbl_deficit.pack(side=tk.RIGHT)

        # Corpo dividido em duas colunas
        corpo = tk.Frame(self.root, bg="#F1F5F9", padx=12, pady=10)
        corpo.pack(fill=tk.BOTH, expand=True)
        corpo.columnconfigure(0, weight=5)
        corpo.columnconfigure(1, weight=7)
        corpo.rowconfigure(0, weight=1)

        self._construir_coluna_esquerda(corpo)
        self._construir_coluna_direita(corpo)

        # Barra inferior
        rodape = tk.Frame(self.root, bg="#E2E8F0", padx=14, pady=6)
        rodape.pack(fill=tk.X)
        self.lbl_rodape = tk.Label(
            rodape,
            text="Selecione uma família na tabela para ver sua rota segura e os abrigos descartados.",
            bg="#E2E8F0",
            fg="#1E293B",
            font=("Segoe UI", 9),
            anchor="w",
        )
        self.lbl_rodape.pack(fill=tk.X)

    def _construir_coluna_esquerda(self, parent: tk.Frame) -> None:
        col_esq = tk.Frame(parent, bg="#F1F5F9")
        col_esq.grid(row=0, column=0, sticky="nsew", padx=(0, 8))
        col_esq.rowconfigure(0, weight=0)
        col_esq.rowconfigure(1, weight=1)
        col_esq.columnconfigure(0, weight=1)

        # Card do Mapa Viário
        card_mapa = tk.LabelFrame(
            col_esq,
            text=" Grafo Viário e Rotas Seguras (Inferido pelo Prolog) ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 10, "bold"),
            padx=8,
            pady=8,
        )
        card_mapa.grid(row=0, column=0, sticky="ew", pady=(0, 10))

        self.canvas_mapa = tk.Canvas(
            card_mapa, width=550, height=295, bg="#F8FAFC", highlightthickness=1, highlightbackground="#CBD5E1"
        )
        self.canvas_mapa.pack(fill=tk.X)

        legenda = tk.Frame(card_mapa, bg="#FFFFFF", pady=4)
        legenda.pack(fill=tk.X)
        for texto, cor in [
            ("Via Livre", "#16A34A"),
            ("Via Alagada", "#2563EB"),
            ("Via Bloqueada", "#DC2626"),
            ("Rota Destacada", "#F59E0B"),
            ("[A] Abrigo", "#0F172A"),
        ]:
            tk.Label(legenda, text=f"● {texto}", fg=cor, bg="#FFFFFF", font=("Segoe UI", 8, "bold")).pack(
                side=tk.LEFT, padx=(0, 10)
            )

        # Card de Controle Dinâmico de Vias
        card_vias = tk.LabelFrame(
            col_esq,
            text=" Controle Dinâmico de Vias (:- dynamic via/4) ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 10, "bold"),
            padx=8,
            pady=8,
        )
        card_vias.grid(row=1, column=0, sticky="nsew")

        botoes_vias = tk.Frame(card_vias, bg="#FFFFFF")
        botoes_vias.pack(fill=tk.X, pady=(0, 6))

        ttk.Button(
            botoes_vias,
            text="Recalcular Plano (SWI-Prolog)",
            style="Primary.TButton",
            command=self.recalcular_plano,
        ).pack(side=tk.LEFT, padx=(0, 6))

        ttk.Button(
            botoes_vias,
            text="Restaurar Cenário Original",
            command=self.carregar_cenario_inicial,
        ).pack(side=tk.LEFT)

        container_scroll = tk.Frame(card_vias, bg="#FFFFFF")
        container_scroll.pack(fill=tk.BOTH, expand=True)

        self.canvas_vias = tk.Canvas(container_scroll, bg="#FFFFFF", highlightthickness=0)
        scrollbar = ttk.Scrollbar(container_scroll, orient="vertical", command=self.canvas_vias.yview)
        self.frame_lista_vias = tk.Frame(self.canvas_vias, bg="#FFFFFF")

        self.frame_lista_vias.bind(
            "<Configure>",
            lambda e: self.canvas_vias.configure(scrollregion=self.canvas_vias.bbox("all")),
        )
        self.canvas_vias.create_window((0, 0), window=self.frame_lista_vias, anchor="nw")
        self.canvas_vias.configure(yscrollcommand=scrollbar.set)

        self.canvas_vias.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        scrollbar.pack(side=tk.RIGHT, fill=tk.Y)

    def _construir_coluna_direita(self, parent: tk.Frame) -> None:
        col_dir = tk.Frame(parent, bg="#F1F5F9")
        col_dir.grid(row=0, column=1, sticky="nsew")
        col_dir.rowconfigure(0, weight=3)
        col_dir.rowconfigure(1, weight=0)
        col_dir.rowconfigure(2, weight=2)
        col_dir.rowconfigure(3, weight=0)
        col_dir.columnconfigure(0, weight=1)

        # Card Plano de Evacuação / Famílias Priorizadas
        card_fam = tk.LabelFrame(
            col_dir,
            text=" Famílias Priorizadas e Alocação em Lote ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 10, "bold"),
            padx=8,
            pady=8,
        )
        card_fam.grid(row=0, column=0, sticky="nsew", pady=(0, 8))

        cols_fam = ("id", "nome", "score", "origem", "pessoas", "perfil", "abrigo", "rota", "dist")
        self.tree_familias = ttk.Treeview(card_fam, columns=cols_fam, show="headings", selectmode="browse")
        cabecalhos_fam = [
            ("id", "ID", 38),
            ("nome", "Responsável", 115),
            ("score", "Score", 48),
            ("origem", "Origem", 88),
            ("pessoas", "Pess.", 45),
            ("perfil", "Vulnerabilidades / Pet", 145),
            ("abrigo", "Abrigo / Situação", 175),
            ("rota", "Rota Segura", 175),
            ("dist", "Dist.", 55),
        ]
        for col_id, titulo, largura in cabecalhos_fam:
            self.tree_familias.heading(col_id, text=titulo)
            anchor = "center" if col_id in ("id", "score", "pessoas", "dist") else "w"
            self.tree_familias.column(col_id, width=largura, anchor=anchor)

        self.tree_familias.tag_configure("alocada", background="#ECFDF5", foreground="#065F46")
        self.tree_familias.tag_configure("nao_alocada", background="#FEF2F2", foreground="#991B1B")
        self.tree_familias.bind("<<TreeviewSelect>>", self._ao_selecionar_familia)

        sb_fam = ttk.Scrollbar(card_fam, orient="vertical", command=self.tree_familias.yview)
        self.tree_familias.configure(yscrollcommand=sb_fam.set)
        self.tree_familias.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        sb_fam.pack(side=tk.RIGHT, fill=tk.Y)

        # Card Explicação de Abrigos Descartados
        card_expl = tk.LabelFrame(
            col_dir,
            text=" Explicação do Prolog: Por que outros abrigos foram descartados? ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 9, "bold"),
            padx=8,
            pady=6,
        )
        card_expl.grid(row=1, column=0, sticky="ew", pady=(0, 8))

        self.lbl_explicacao = tk.Label(
            card_expl,
            text="Clique em qualquer família acima para inspecionar os motivos de descarte de cada abrigo.",
            bg="#FFFFFF",
            fg="#334155",
            font=("Segoe UI", 9),
            justify=tk.LEFT,
            anchor="w",
        )
        self.lbl_explicacao.pack(fill=tk.X)

        # Card Abrigos
        card_abr = tk.LabelFrame(
            col_dir,
            text=" Abrigos Disponíveis e Capacidade Restante ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 10, "bold"),
            padx=8,
            pady=8,
        )
        card_abr.grid(row=2, column=0, sticky="nsew", pady=(0, 8))

        cols_abr = ("nome", "bairro", "ocupacao", "restantes", "pcd", "pets", "familias")
        self.tree_abrigos = ttk.Treeview(card_abr, columns=cols_abr, show="headings", selectmode="none")
        cabecalhos_abr = [
            ("nome", "Abrigo", 210),
            ("bairro", "Bairro", 92),
            ("ocupacao", "Ocupação (Ini -> Fin)", 130),
            ("restantes", "Vagas Livres", 85),
            ("pcd", "PcD", 48),
            ("pets", "Pets", 48),
            ("familias", "Famílias Alocadas", 155),
        ]
        for col_id, titulo, largura in cabecalhos_abr:
            self.tree_abrigos.heading(col_id, text=titulo)
            anchor = "center" if col_id in ("ocupacao", "restantes", "pcd", "pets") else "w"
            self.tree_abrigos.column(col_id, width=largura, anchor=anchor)

        sb_abr = ttk.Scrollbar(card_abr, orient="vertical", command=self.tree_abrigos.yview)
        self.tree_abrigos.configure(yscrollcommand=sb_abr.set)
        self.tree_abrigos.pack(side=tk.LEFT, fill=tk.BOTH, expand=True)
        sb_abr.pack(side=tk.RIGHT, fill=tk.Y)

        # Card Consulta Pontual de Rota Segura
        card_rota = tk.LabelFrame(
            col_dir,
            text=" Consulta Direta de Rota Segura (melhor_rota_segura_veiculo/5) ",
            bg="#FFFFFF",
            fg="#0F172A",
            font=("Segoe UI", 10, "bold"),
            padx=8,
            pady=8,
        )
        card_rota.grid(row=3, column=0, sticky="ew")

        tk.Label(card_rota, text="Origem:", bg="#FFFFFF", font=("Segoe UI", 9, "bold")).pack(side=tk.LEFT)
        self.var_origem_rota = tk.StringVar()
        self.cmb_origem_rota = ttk.Combobox(
            card_rota, textvariable=self.var_origem_rota, state="readonly", width=14
        )
        self.cmb_origem_rota.pack(side=tk.LEFT, padx=(4, 10))

        tk.Label(card_rota, text="Destino:", bg="#FFFFFF", font=("Segoe UI", 9, "bold")).pack(side=tk.LEFT)
        self.var_destino_rota = tk.StringVar()
        self.cmb_destino_rota = ttk.Combobox(
            card_rota, textvariable=self.var_destino_rota, state="readonly", width=14
        )
        self.cmb_destino_rota.pack(side=tk.LEFT, padx=(4, 10))

        ttk.Button(
            card_rota,
            text="Consultar Rota no Prolog",
            command=self.consultar_rota_pontual,
        ).pack(side=tk.LEFT, padx=(0, 10))

        self.lbl_resultado_rota = tk.Label(
            card_rota, text="", bg="#FFFFFF", fg="#0F172A", font=("Segoe UI", 9, "bold")
        )
        self.lbl_resultado_rota.pack(side=tk.LEFT, fill=tk.X, expand=True)

    # ------------------------------------------------------------------
    # Comunicação com o SWI-Prolog (sem nenhuma regra de negócio aqui)
    # ------------------------------------------------------------------

    def _coletar_vias_ui(self) -> list[dict]:
        return [
            {"origem": origem, "destino": destino, "status": var.get()}
            for origem, destino, var in self.controles_vias
        ]

    def _metodo_selecionado(self) -> str:
        return OPCOES_METODO.get(self.var_metodo.get(), "guloso")

    def _veiculo_selecionado(self) -> str:
        return OPCOES_VEICULO.get(self.var_veiculo.get(), "carro_comum")

    def carregar_cenario_inicial(self) -> None:
        self.var_chuva.set(120)
        self._executar_consulta_plano(vias_override=None, chuva_mm=None, cenario=None)

    def recalcular_plano(self) -> None:
        self._executar_consulta_plano(vias_override=self._coletar_vias_ui(), chuva_mm=None, cenario=None)

    def aplicar_cenario_nomeado(self, nome: str, chuva_mm: int) -> None:
        self.var_chuva.set(chuva_mm)
        self._executar_consulta_plano(vias_override=None, chuva_mm=None, cenario=nome)

    def aplicar_chuva_el_nino(self) -> None:
        try:
            chuva = int(self.var_chuva.get())
        except (tk.TclError, ValueError):
            messagebox.showwarning("Valor inválido", "Informe um valor numérico de chuva em milímetros.")
            return
        self._executar_consulta_plano(vias_override=None, chuva_mm=chuva, cenario=None)

    def _executar_consulta_plano(
        self, vias_override: list[dict] | None, chuva_mm: int | None, cenario: str | None
    ) -> None:
        payload: dict = {
            "acao": "estado_e_plano",
            "metodo": self._metodo_selecionado(),
            "veiculo": self._veiculo_selecionado(),
        }
        if cenario is not None:
            payload["cenario"] = cenario
        elif chuva_mm is not None:
            payload["chuva_mm"] = chuva_mm
        if vias_override is not None:
            payload["vias"] = vias_override

        try:
            resposta, tempo_ms = consultar_prolog(payload)
        except Exception as exc:
            messagebox.showerror("Erro de Comunicação com SWI-Prolog", str(exc))
            return

        self.estado_atual = resposta
        self.rota_destacada = []
        self.rotulo_rota_destacada = ""
        self.lbl_status_motor.config(text=f"Motor SWI-Prolog: OK ({tempo_ms:.0f} ms)")
        self.lbl_resultado_rota.config(text="")
        self.lbl_explicacao.config(
            text="Clique em qualquer família acima para inspecionar os motivos de descarte de cada abrigo."
        )

        m = resposta.get("metricas", {})
        self.lbl_metricas.config(
            text=(
                f"Alocadas: {m.get('alocadas', 0)} | "
                f"Prioridade: {m.get('prioridade_total', 0)} | "
                f"Distância Total: {m.get('distancia_total', 0)} km"
            )
        )

        if resposta.get("plano_valido", False):
            self.lbl_auditoria.config(text="plano_valido: VÁLIDO ✓", bg="#DCFCE7", fg="#166534")
        else:
            self.lbl_auditoria.config(text="plano_valido: INVÁLIDO ✗", bg="#FEE2E2", fg="#991B1B")

        d = resposta.get("deficit", {})
        tot_sem = d.get("total_pessoas", 0)
        if tot_sem == 0:
            self.lbl_deficit.config(text="Déficit: 0 pessoas sem abrigo", fg="#166534")
        else:
            self.lbl_deficit.config(
                text=(
                    f"Déficit: {tot_sem} pess. sem abrigo "
                    f"(vagas: {d.get('geral', 0)} gerais, {d.get('pcd', 0)} PcD, {d.get('pet', 0)} Pet "
                    f"| bloqueio: {d.get('por_bloqueio', 0)})"
                ),
                fg="#991B1B",
            )

        self._popular_combos_bairros()
        self._popular_controles_vias()
        self._popular_tabela_familias()
        self._popular_tabela_abrigos()
        self._desenhar_mapa()

    def consultar_rota_pontual(self) -> None:
        origem = self.var_origem_rota.get()
        destino = self.var_destino_rota.get()
        if not origem or not destino:
            return

        payload = {
            "acao": "consultar_rota",
            "origem": origem,
            "destino": destino,
            "veiculo": self._veiculo_selecionado(),
            "vias": self._coletar_vias_ui(),
        }
        try:
            resposta, tempo_ms = consultar_prolog(payload)
        except Exception as exc:
            messagebox.showerror("Erro de Comunicação com SWI-Prolog", str(exc))
            return

        self.lbl_status_motor.config(text=f"Motor SWI-Prolog: OK ({tempo_ms:.0f} ms)")
        if resposta.get("encontrada"):
            caminho = resposta["caminho"]
            dist = resposta["distancia"]
            self.rota_destacada = caminho
            self.rotulo_rota_destacada = f"Rota {origem} -> {destino} ({dist} km efetivos)"
            self.lbl_resultado_rota.config(text=f"{' -> '.join(caminho)} ({dist} km)", fg="#047857")
            self.lbl_rodape.config(
                text=f"Rota encontrada pelo Prolog: {' -> '.join(caminho)} ({dist} km efetivos)"
            )
        else:
            self.rota_destacada = []
            self.rotulo_rota_destacada = ""
            msg = resposta.get("mensagem", "Sem rota disponível.")
            self.lbl_resultado_rota.config(text="Sem rota segura!", fg="#DC2626")
            self.lbl_rodape.config(text=msg)

        self._desenhar_mapa()

    # ------------------------------------------------------------------
    # Atualização dos widgets com dados retornados pelo Prolog
    # ------------------------------------------------------------------

    def _popular_combos_bairros(self) -> None:
        ids = [b["id"] for b in self.estado_atual.get("bairros", [])]
        self.cmb_origem_rota["values"] = ids
        self.cmb_destino_rota["values"] = ids
        if ids:
            if self.var_origem_rota.get() not in ids:
                self.var_origem_rota.set(ids[0])
            if self.var_destino_rota.get() not in ids:
                self.var_destino_rota.set(ids[-1])

    def _popular_controles_vias(self) -> None:
        for widget in self.frame_lista_vias.winfo_children():
            widget.destroy()
        self.controles_vias.clear()

        for via in self.estado_atual.get("vias", []):
            linha = tk.Frame(self.frame_lista_vias, bg="#FFFFFF", pady=2)
            linha.pack(fill=tk.X, expand=True)

            rotulo = f"{via['origem']} <-> {via['destino']} ({via['distancia']} km)"
            tk.Label(
                linha, text=rotulo, bg="#FFFFFF", fg="#1E293B", font=("Segoe UI", 9), width=32, anchor="w"
            ).pack(side=tk.LEFT)

            var_status = tk.StringVar(value=via["status"])
            cmb = ttk.Combobox(
                linha,
                textvariable=var_status,
                values=("livre", "alagada", "bloqueada"),
                state="readonly",
                width=12,
            )
            cmb.pack(side=tk.LEFT, padx=(6, 0))
            cmb.bind("<<ComboboxSelected>>", lambda _e: self.recalcular_plano())
            self.controles_vias.append((via["origem"], via["destino"], var_status))

    def _popular_tabela_familias(self) -> None:
        for item in self.tree_familias.get_children():
            self.tree_familias.delete(item)

        for fam in self.estado_atual.get("familias", []):
            tags_perfil = []
            if fam["pcd"] == "sim":
                tags_perfil.append("PcD")
            if fam["idoso"] == "sim":
                tags_perfil.append("Idoso")
            if fam["crianca"] == "sim":
                tags_perfil.append("Criança")
            if fam["pet"] == "sim":
                tags_perfil.append("Pet")
            perfil_str = ", ".join(tags_perfil) if tags_perfil else "Padrão"

            if fam["alocada"]:
                abrigo_str = fam["abrigo_nome"]
                rota_str = " -> ".join(fam["rota"])
                dist_str = f"{fam['distancia']} km"
                tag_row = ("alocada",)
            else:
                motivo_legivel = ROTULOS_MOTIVO.get(fam["motivo"], fam["motivo"])
                abrigo_str = f"SEM ABRIGO ({fam['motivo']})"
                rota_str = motivo_legivel
                dist_str = "-"
                tag_row = ("nao_alocada",)

            self.tree_familias.insert(
                "",
                tk.END,
                iid=fam["id"],
                values=(
                    fam["id"],
                    fam["nome"],
                    fam["prioridade"],
                    fam["bairro_origem"],
                    fam["pessoas"],
                    perfil_str,
                    abrigo_str,
                    rota_str,
                    dist_str,
                ),
                tags=tag_row,
            )

    def _popular_tabela_abrigos(self) -> None:
        for item in self.tree_abrigos.get_children():
            self.tree_abrigos.delete(item)

        for abr in self.estado_atual.get("abrigos", []):
            ocup_str = f"{abr['ocupacao_inicial']} -> {abr['ocupacao_final']} / {abr['capacidade_total']}"
            fams_str = ", ".join(abr["familias_alocadas"]) if abr["familias_alocadas"] else "-"
            self.tree_abrigos.insert(
                "",
                tk.END,
                values=(
                    abr["nome"],
                    abr["bairro"],
                    ocup_str,
                    abr["vagas_restantes"],
                    abr["acessivel_pcd"],
                    abr["aceita_pets"],
                    fams_str,
                ),
            )

    def _ao_selecionar_familia(self, _event: tk.Event) -> None:
        selecao = self.tree_familias.selection()
        if not selecao:
            return
        fam_id = selecao[0]
        for fam in self.estado_atual.get("familias", []):
            if fam["id"] == fam_id:
                descartados = fam.get("abrigos_descartados", [])
                linhas_desc = [
                    f"• {d['nome']}: {ROTULOS_DESCARTE.get(d['motivo'], d['motivo'])}"
                    for d in descartados
                ]
                self.lbl_explicacao.config(
                    text="\n".join(linhas_desc) if linhas_desc else "Nenhum abrigo descartado."
                )

                if fam["alocada"]:
                    self.rota_destacada = fam["rota"]
                    self.rotulo_rota_destacada = f"{fam['id']} ({fam['nome']}) -> {fam['abrigo_nome']}"
                    self.lbl_rodape.config(
                        text=(
                            f"[{fam['id']}] {fam['nome']} (Score {fam['prioridade']}) | "
                            f"Abrigo: {fam['abrigo_nome']} | Rota: {' -> '.join(fam['rota'])} ({fam['distancia']} km)"
                        )
                    )
                else:
                    self.rota_destacada = []
                    self.rotulo_rota_destacada = ""
                    motivo = ROTULOS_MOTIVO.get(fam["motivo"], fam["motivo"])
                    self.lbl_rodape.config(
                        text=f"[ALERTA] {fam['id']} ({fam['nome']}) não alocada: {motivo}"
                    )
                break
        self._desenhar_mapa()

    # ------------------------------------------------------------------
    # Renderização do grafo no Canvas
    # ------------------------------------------------------------------

    def _desenhar_mapa(self) -> None:
        c = self.canvas_mapa
        c.delete("all")

        for via in self.estado_atual.get("vias", []):
            o, d = via["origem"], via["destino"]
            if o not in COORDENADAS_MAPA or d not in COORDENADAS_MAPA:
                continue
            x1, y1 = COORDENADAS_MAPA[o]
            x2, y2 = COORDENADAS_MAPA[d]
            cor = CORES_STATUS_VIA.get(via["status"], "#64748B")
            dash = None if via["status"] == "livre" else (6, 4)

            c.create_line(x1, y1, x2, y2, fill=cor, width=3, dash=dash)

            mx, my = (x1 + x2) / 2, (y1 + y2) / 2
            c.create_rectangle(mx - 17, my - 8, mx + 17, my + 8, fill="#FFFFFF", outline="#CBD5E1")
            c.create_text(mx, my, text=f"{via['distancia']}km", fill=cor, font=("Segoe UI", 8, "bold"))

        bairros_com_abrigo = {abr["bairro"] for abr in self.estado_atual.get("abrigos", [])}
        caixas_nos: dict[str, tuple[float, float]] = {}
        itens_nos: list[tuple[int, float, float, float, float, str, str, int]] = []

        for bairro in self.estado_atual.get("bairros", []):
            bid = bairro["id"]
            if bid not in COORDENADAS_MAPA:
                continue
            x, y = COORDENADAS_MAPA[bid]
            em_rota = bid in self.rota_destacada
            borda = "#D97706" if em_rota else "#1E293B"
            preenchimento = "#FEF3C7" if em_rota else "#FFFFFF"
            largura_borda = 3 if em_rota else 2

            sufixo = " [A]" if bid in bairros_com_abrigo else ""
            rotulo = f"{bid}{sufixo}"
            txt_id = c.create_text(x, y, text=rotulo, fill="#0F172A", font=("Segoe UI", 9, "bold"))
            x0, y0, x1_b, y1_b = c.bbox(txt_id)
            half_w = (x1_b - x0) / 2 + 10
            half_h = (y1_b - y0) / 2 + 5
            caixas_nos[bid] = (half_w, half_h)
            itens_nos.append((txt_id, x0 - 10, y0 - 5, x1_b + 10, y1_b + 5, preenchimento, borda, largura_borda))

        if len(self.rota_destacada) >= 2:
            for idx in range(len(self.rota_destacada) - 1):
                u = self.rota_destacada[idx]
                v = self.rota_destacada[idx + 1]
                if u in COORDENADAS_MAPA and v in COORDENADAS_MAPA:
                    x1, y1 = COORDENADAS_MAPA[u]
                    x2, y2 = COORDENADAS_MAPA[v]
                    dx, dy = x2 - x1, y2 - y1
                    half_w, half_h = caixas_nos.get(v, (30.0, 16.0))
                    tx = (half_w + 3) / abs(dx) if dx != 0 else 1e9
                    ty = (half_h + 3) / abs(dy) if dy != 0 else 1e9
                    t = min(tx, ty, 0.9)
                    ax2 = x2 - dx * t
                    ay2 = y2 - dy * t
                    c.create_line(
                        x1, y1, ax2, ay2, fill="#F59E0B", width=6, arrow=tk.LAST, arrowshape=(12, 15, 5)
                    )

        for txt_id, rx0, ry0, rx1, ry1, preenchimento, borda, largura_borda in itens_nos:
            c.create_rectangle(
                rx0, ry0, rx1, ry1, fill=preenchimento, outline=borda, width=largura_borda
            )
            c.tag_raise(txt_id)

        if self.rotulo_rota_destacada:
            c.create_text(
                10, 12, text=self.rotulo_rota_destacada, anchor="w", fill="#B45309", font=("Segoe UI", 9, "bold")
            )


def main() -> None:
    root = tk.Tk()
    DefesaCivilApp(root)
    root.mainloop()


if __name__ == "__main__":
    main()
