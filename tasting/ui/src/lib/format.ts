export function fmtCost(usd: number): string {
  if (usd < 0.0001) return "$0.0000"
  if (usd < 0.01) return `$${usd.toFixed(4)}`
  return `$${usd.toFixed(3)}`
}

export function fmtMs(ms: number): string {
  if (ms < 1000) return `${ms}ms`
  if (ms < 60_000) return `${(ms / 1000).toFixed(1)}s`
  return `${(ms / 60_000).toFixed(1)}m`
}

export function fmtPct(value: number): string {
  return `${(value * 100).toFixed(1)}%`
}

export function fmtAccuracy(correct: number, n: number): string {
  if (n === 0) return "—"
  return `${((correct / n) * 100).toFixed(1)}%`
}

export function fmtHash(hash: string, len = 8): string {
  return hash.slice(0, len)
}

export function fmtDate(iso: string): string {
  const d = new Date(iso)
  return d.toLocaleDateString("en-US", { month: "short", day: "numeric" }) +
    " " + d.toLocaleTimeString("en-US", { hour: "2-digit", minute: "2-digit" })
}

export function fmtRelative(iso: string): string {
  const diff = Date.now() - new Date(iso).getTime()
  const mins = Math.floor(diff / 60_000)
  if (mins < 1) return "just now"
  if (mins < 60) return `${mins}m ago`
  const hrs = Math.floor(mins / 60)
  if (hrs < 24) return `${hrs}h ago`
  return `${Math.floor(hrs / 24)}d ago`
}

export function fmtTokens(n?: number): string {
  if (!n) return "—"
  if (n > 1000) return `${(n / 1000).toFixed(1)}k`
  return String(n)
}
