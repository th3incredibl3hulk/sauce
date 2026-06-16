import { create } from "zustand"
import { persist, createJSONStorage } from "zustand/middleware"
import type { PreflightGate } from "../api/types"

export interface WizardState {
  step: number

  // Step 1 — Engine
  engineType: "http" | "stdio"
  engineId: string
  engineUrl: string
  engineHeaders: Record<string, string>
  engineCommand: string
  engineArgs: string[]

  // Step 2 — Benchmark
  dataset: string
  mode: "retrieval-only" | "agentic"
  slice: string
  limit: number | null

  // Step 3 — Review
  evaluators: string[] | null
  dryRunHash: string | null
  preflight: PreflightGate[]
  cellId: string | null
  probeStatus: "idle" | "probing" | "ok" | "warn" | "error"
  probeMessage: string | null

  // Actions
  setStep(n: number): void
  setEngine(partial: Partial<WizardState>): void
  setBenchmark(partial: Partial<WizardState>): void
  setReview(partial: Partial<WizardState>): void
  reset(): void
}

const defaults: Omit<WizardState, "setStep" | "setEngine" | "setBenchmark" | "setReview" | "reset"> = {
  step: 0,
  engineType: "http",
  engineId: "",
  engineUrl: "",
  engineHeaders: {},
  engineCommand: "",
  engineArgs: [],
  dataset: "",
  mode: "retrieval-only",
  slice: "",
  limit: null,
  evaluators: null,
  dryRunHash: null,
  preflight: [],
  cellId: null,
  probeStatus: "idle",
  probeMessage: null,
}

export const useWizardStore = create<WizardState>()(
  persist(
    (set) => ({
      ...defaults,
      setStep: (n) => set({ step: n }),
      setEngine: (p) => set(p),
      setBenchmark: (p) => set(p),
      setReview: (p) => set(p),
      reset: () => set(defaults),
    }),
    {
      name: "tasting-wizard",
      storage: createJSONStorage(() => sessionStorage),
    }
  )
)
