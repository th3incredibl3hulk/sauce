import type { RunState, VerdictOut } from "./types"

export type SseStatus = "open" | "reconnecting" | "closed"

export type SseEvent =
  | { event: "state_changed"; data: { run_id: string; state: RunState } }
  | { event: "verdict_appended"; id: string; data: { run_id: string; verdict: VerdictOut } }
  | { event: "done"; data: { run_id: string; state: RunState } }
  | { event: "heartbeat"; data: { run_id: string } }

type Listener = (event: SseEvent) => void

const BACKOFF = [1000, 2000, 5000]

export function connectRunEvents(
  runId: string,
  onEvent: Listener,
  onStatus: (s: SseStatus) => void
): () => void {
  let es: EventSource | null = null
  let destroyed = false
  let cursor: string | null = null
  let attempt = 0
  let retryTimer: ReturnType<typeof setTimeout> | null = null

  function connect() {
    if (destroyed) return
    const url = cursor
      ? `/v1/runs/${runId}/events?cursor=${encodeURIComponent(cursor)}`
      : `/v1/runs/${runId}/events`
    es = new EventSource(url)
    onStatus("open")

    es.addEventListener("state_changed", (e: MessageEvent) => {
      attempt = 0
      const data = JSON.parse(e.data)
      onEvent({ event: "state_changed", data })
    })

    es.addEventListener("verdict_appended", (e: MessageEvent) => {
      attempt = 0
      if (e.lastEventId) cursor = e.lastEventId
      const data = JSON.parse(e.data)
      onEvent({ event: "verdict_appended", id: e.lastEventId, data })
    })

    es.addEventListener("done", (e: MessageEvent) => {
      const data = JSON.parse(e.data)
      onEvent({ event: "done", data })
      es?.close()
      onStatus("closed")
    })

    es.addEventListener("heartbeat", (e: MessageEvent) => {
      const data = JSON.parse(e.data)
      onEvent({ event: "heartbeat", data })
    })

    es.onerror = () => {
      es?.close()
      if (destroyed) return
      onStatus("reconnecting")
      const delay = BACKOFF[Math.min(attempt, BACKOFF.length - 1)]
      attempt++
      retryTimer = setTimeout(connect, delay)
    }
  }

  connect()

  return () => {
    destroyed = true
    if (retryTimer) clearTimeout(retryTimer)
    es?.close()
    onStatus("closed")
  }
}
