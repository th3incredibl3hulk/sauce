import path from "path"
import { defineConfig } from "vite"
import react from "@vitejs/plugin-react"
import tailwindcss from "@tailwindcss/vite"

export default defineConfig({
  plugins: [react(), tailwindcss()],
  resolve: {
    alias: {
      "@": path.resolve(__dirname, "./src"),
    },
  },
  server: {
    proxy: {
      "/v1": "http://localhost:8765",
      "/healthz": "http://localhost:8765",
      "/readyz": "http://localhost:8765",
      "/openapi.json": "http://localhost:8765",
    },
  },
})
