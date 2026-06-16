import path from "path";
import { defineConfig, loadEnv } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { TanStackRouterVite } from "@tanstack/router-plugin/vite";

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), "");
  return {
  plugins: [TanStackRouterVite(), react(), tailwindcss()],
  define: {
    __SKILLS_FF__: JSON.stringify(env.SKILLS_FF === "true"),
    __PIPELINE_FF__: JSON.stringify(env.PIPELINE_FF === "true"),
    __WARNINGS_FF__: JSON.stringify(env.WARNINGS_FF === "true"),
    __ONTOLOGIES_FF__: JSON.stringify(env.ONTOLOGIES_FF === "true"),
  },
  resolve: {
    alias: {
      "@": path.resolve(__dirname, "./src"),
    },
  },
  server: {
    proxy: {
      "/api": "http://localhost:3000",
      "/marketplace": "http://localhost:3000",
    },
  },
  };
});
