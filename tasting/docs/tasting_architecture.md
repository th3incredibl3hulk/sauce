# Tasting — Architecture Diagram

## System Overview

```mermaid
flowchart TD
    subgraph UPSTREAM["Upstream Sources"]
        HF["HuggingFace / GitHub\n/ Vendor Bundle"]
    end

    subgraph INGEST["Ingest Layer"]
        SRC["datasets/_sources/\n(gitignored raw artefacts)"]
        TX["datasets/transformers/<name>.py\n(idempotent transformer)"]
        DS["datasets/<id>@<ver>/\ntasks.jsonl + corpus/ + manifest.json"]
    end

    subgraph CELL["Experiment Definition"]
        YAML["cells/<bench>/<name>.yaml\n(Cell YAML — schema v4)"]
        LOADER["cell_loader.py\n(default-merge pipeline)"]
        MANIFEST["manifest.json\n(task_type → default evaluators\n+ reporters + budget_policy)"]
    end

    subgraph ENGINE["Engine Layer  (MCP only)"]
        SHIM["MCP Shim\n(stdio subprocess or HTTP)"]
        PRIMARY["Primary Engine\nsearch(q,k) + get(id)"]
        SIDECAR["Sidecars\n(redshift, brain, …)"]
    end

    subgraph HARNESS["Harness Core"]
        ORCH["orchestrator.py"]
        RUNNER["Runner\n(claude-agent-sdk)"]
        BUDGET["Budget Tracker\nB = b_base + 2·m_amb + 2·λ_pat"]
        EVAL["Evaluators\nrecall@k · sql-exec · tau2-pass · llm-judge"]
    end

    subgraph RESULTS["Run Artefacts"]
        RUNS["runs/<run_id>/\nverdicts.jsonl · report.md · traces/"]
    end

    subgraph SERVICE["Service Layer"]
        API["FastAPI service\ntasting/service/  :8765"]
        UI["React UI\ntasting/ui/  :5173"]
    end

    HF -->|"tasting ingest <bench>"| SRC
    SRC --> TX
    TX --> DS

    DS --> LOADER
    YAML --> LOADER
    MANIFEST --> LOADER

    LOADER --> ORCH

    ORCH --> RUNNER
    RUNNER <-->|"MCP JSON-RPC"| SHIM
    SHIM --> PRIMARY
    SHIM --> SIDECAR

    RUNNER -->|"tool_result events"| ORCH
    ORCH --> BUDGET
    BUDGET -->|"budget exhausted → stop"| ORCH
    ORCH --> EVAL
    EVAL --> RUNS

    RUNS --> API
    API -->|"SSE /v1/runs/{id}/events"| UI
```

---

## Cell → Run Lifecycle

```mermaid
sequenceDiagram
    participant User
    participant CLI as tasting CLI
    participant CL as cell_loader.py
    participant ORCH as orchestrator.py
    participant RUNNER as claude-agent-sdk runner
    participant ENGINE as Engine MCP server
    participant EVAL as Evaluators

    User->>CLI: tasting validate <cell.yaml>
    CLI->>CL: load + default-merge
    CL-->>CLI: resolved config
    CLI->>ENGINE: MCP probe (tools/list)
    ENGINE-->>CLI: tool schemas
    CLI-->>User: ✓ validation passed

    User->>CLI: tasting run --cell <name> [--limit N]
    CLI->>CL: load cell
    CL->>ORCH: TaskBatch (tasks × budget)

    loop per task
        ORCH->>RUNNER: run(task, system_prompt, budget)
        loop until budget exhausted or agent stops
            RUNNER->>ENGINE: tool call (search / get / execute_sql …)
            ENGINE-->>RUNNER: tool result
        end
        RUNNER-->>ORCH: TraceEvents[]
        ORCH->>EVAL: evaluate(trace, task.gold)
        EVAL-->>ORCH: Verdict
    end

    ORCH->>ORCH: write verdicts.jsonl + report.md
    ORCH-->>User: runs/<run_id>/
```

---

## Data Shapes

```mermaid
erDiagram
    CELL_YAML {
        string schema_version
        string id
        string dataset
        string slice
        string corpus
        object engine
        object runner
        object budget_policy
        list evaluators
    }

    MANIFEST {
        string id
        string version
        string task_type
        list default_evaluators
        list default_reporters
        string default_budget_policy
    }

    TASK {
        string task_id
        string selected_database
        string question
        string gold_sql
        list external_knowledge
        int ambiguity_count
    }

    VERDICT {
        string task_id
        string run_id
        float exec_accuracy
        float recall_at_k
        float col_f1
        float reward
        int sql_exec_error_kind
        list trace_events
    }

    ENGINE_HIT {
        string id
        float score
        string title
        string snippet
    }

    CELL_YAML ||--|| MANIFEST : "dataset → resolves defaults"
    MANIFEST ||--o{ TASK : "tasks.jsonl"
    TASK ||--|| VERDICT : "evaluated to"
    VERDICT ||--o{ ENGINE_HIT : "trace_events contain"
```

---

## Engine MCP Contract

```mermaid
flowchart LR
    subgraph HARNESS["Harness (caller)"]
        R["Runner"]
    end

    subgraph MCP["MCP Server (engine)"]
        S["search(q, k)\n→ [{id, score, title, snippet}]\n(200-char truncated snippets)"]
        G["get(id)\n→ full document body\n(agent MUST call after search)"]
        X["execute_sql(sql)\n(sidecar — Redshift / BIRD db)"]
    end

    subgraph ID_NORM["ID Normalisation"]
        IF["id_field in cell YAML\ne.g. aliases.0 for Brain\n(default: id)"]
    end

    R -- "tools/list" --> MCP
    R -- "tool call" --> S
    R -- "tool call" --> G
    R -- "tool call" --> X

    S -- "hit[id_field] → canonical_id" --> IF
    IF -- "matched vs gold kb-N" --> RECALL["recall@k evaluator"]
```

---

## Benchmark Families

```mermaid
flowchart TD
    subgraph BENCH["Active Benchmarks (v4)"]
        BI["bird-interact@1.0.0\nBIRD-Interact ICLR 2026\nBI + DM tasks · user_sim · db_exec"]
        T2["tau2-banking-knowledge@v1.0.0\nτ²-bench · stateful customer-service\nbanking_knowledge domain only"]
        C["text-to-sql-collibra@0.1.0\nCollibra + Redshift · NL→SQL\nScenario ladder S1–S4"]
    end

    subgraph CELLS_BI["BIRD-Interact cells"]
        BI --> BI_GREP["grep-retrieval-only\n(free floor — no API cost)"]
        BI --> BI_BASH["bash-agentic\n(bash shim · file search)"]
        BI --> BI_BRAIN["brain-agentic\n(Brain HTTP MCP · Wave 13 aliases)"]
        BI --> BI_BRAIN_R["brain-retrieval-only"]
    end

    subgraph CELLS_T2["τ²-bench cells"]
        T2 --> T2_BASH["bash-agentic\n(tau2 MCP shim · in-memory db)"]
    end

    subgraph CELLS_C["Collibra cells"]
        C --> C_S1["redshift-agentic — S1 DB only"]
        C --> C_S2["collibra-agentic — S2 DB + catalog"]
        C --> C_S3["collibra-with-skill — S3 + analyst skill"]
        C --> C_S4["collibra-with-brain — S4 + Brain"]
    end
```

---

## Service & UI

```mermaid
flowchart LR
    subgraph BACKEND["FastAPI Service  :8765"]
        R1["GET /v1/runs"]
        R2["POST /v1/runs"]
        R3["GET /v1/runs/{id}/events\n(SSE · cursor-resume)"]
        R4["GET /v1/runs/{id}/verdicts"]
        R5["GET /v1/cells"]
        R6["GET /v1/compare/{a}/{b}"]
    end

    subgraph FRONTEND["React UI  :5173"]
        LB["/  Leaderboard\nfilter · highlight comparable"]
        WIZ["/new  Wizard\nEngine → Benchmark → Launch"]
        RUN["/runs/:id  Run Detail\nSSE live feed · cancel"]
        VRD["/runs/:id/verdicts  Verdicts\npaginated · filterable"]
        TRC["/runs/:id/traces/:taskId  Trace Viewer"]
        CMP["/compare/:a/:b  Compare\nconfig diff + bar chart"]
        CEL["/cells  Cells Admin"]
    end

    subgraph STORE["Persistence"]
        FS["runs/<run_id>/\nverdicts.jsonl · report.md"]
    end

    R1 --> LB
    R2 --> WIZ
    R3 -->|"SSE events"| RUN
    R4 --> VRD
    R4 --> TRC
    R6 --> CMP
    R5 --> CEL

    FS --> BACKEND
```
