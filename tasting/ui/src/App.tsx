import { createBrowserRouter, RouterProvider, Navigate } from "react-router-dom"
import { Layout } from "./routes/Layout"
import { Home } from "./routes/Home"
import { Wizard } from "./routes/Wizard"
import { Run } from "./routes/Run"
import { RunVerdicts } from "./routes/Verdicts"
import { Trace } from "./routes/Trace"
import { Compare } from "./routes/Compare"
import { Cells } from "./routes/Cells"
import { CellDetail } from "./routes/CellDetail"
import { Runs } from "./routes/Runs"

const router = createBrowserRouter([
  {
    path: "/",
    element: <Layout />,
    children: [
      { index: true, element: <Home /> },
      { path: "new", element: <Wizard /> },
      { path: "runs", element: <Runs /> },
      { path: "runs/:runId", element: <Run /> },
      { path: "runs/:runId/verdicts", element: <RunVerdicts /> },
      { path: "runs/:runId/traces/:taskId", element: <Trace /> },
      { path: "compare/:runA/:runB", element: <Compare /> },
      { path: "cells", element: <Cells /> },
      { path: "cells/:cellId", element: <CellDetail /> },
      { path: "*", element: <Navigate to="/" replace /> },
    ],
  },
])

export function App() {
  return <RouterProvider router={router} />
}
