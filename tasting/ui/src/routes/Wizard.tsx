import { cn } from "@/lib/utils"
import { useWizardStore } from "@/store/wizard"
import { EngineStep } from "./steps/EngineStep"
import { BenchmarkStep } from "./steps/BenchmarkStep"
import { ReviewStep } from "./steps/ReviewStep"

const STEPS = [
  { label: "Engine" },
  { label: "Benchmark" },
  { label: "Review" },
]

function StepIndicator({ current }: { current: number }) {
  return (
    <nav className="flex items-center gap-0 mb-8">
      {STEPS.map((step, i) => {
        const done = i < current
        const active = i === current
        return (
          <div key={step.label} className="flex items-center">
            <div className="flex items-center gap-2">
              <div
                className={cn(
                  "flex items-center justify-center size-7 rounded-full text-sm font-medium transition-colors",
                  done  && "bg-primary text-primary-foreground",
                  active && "bg-primary/10 border-2 border-primary text-primary",
                  !done && !active && "bg-muted text-muted-foreground"
                )}
              >
                {done ? "✓" : i + 1}
              </div>
              <span
                className={cn(
                  "text-sm font-medium",
                  active ? "text-foreground" : "text-muted-foreground"
                )}
              >
                {step.label}
              </span>
            </div>
            {i < STEPS.length - 1 && (
              <div
                className={cn(
                  "mx-3 h-0.5 w-12",
                  i < current ? "bg-primary" : "bg-border"
                )}
              />
            )}
          </div>
        )
      })}
    </nav>
  )
}

export function Wizard() {
  const { step, setStep } = useWizardStore()

  return (
    <div className="px-8 py-8 max-w-2xl mx-auto">
      <div className="mb-8">
        <h2 className="font-heading text-2xl font-semibold tracking-tight">Plug & run</h2>
        <p className="text-sm text-muted-foreground mt-1">
          Register your context engine, choose a benchmark, and launch an evaluation.
        </p>
      </div>

      <StepIndicator current={step} />

      <div className="border border-border bg-card p-6 shadow-sm">
        {step === 0 && (
          <EngineStep onNext={() => setStep(1)} />
        )}
        {step === 1 && (
          <BenchmarkStep onBack={() => setStep(0)} onNext={() => setStep(2)} />
        )}
        {step === 2 && (
          <ReviewStep onBack={() => setStep(1)} />
        )}
      </div>
    </div>
  )
}
