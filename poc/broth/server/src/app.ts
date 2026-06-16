import { Hono } from "hono";
import { cors } from "hono/cors";
import { logger } from "hono/logger";
import { documentRoutes } from "./routes/documents.js";
import { ontologyRoutes } from "./routes/ontologies.js";
import { conversationRoutes } from "./routes/conversations.js";
import { collibraRoutes } from "./routes/collibra.js";
import { confluenceRoutes } from "./routes/confluence.js";
import { projectRoutes } from "./routes/projects.js";
import { sourceJobRoutes } from "./routes/source-jobs.js";
import { factRoutes } from "./routes/facts.js";
import { warningRoutes } from "./routes/warnings.js";
import { skillRoutes } from "./routes/skills.js";
import { marketplaceRoutes } from "./routes/marketplace.js";
import { settingsRoutes } from "./routes/settings.js";
import { mcpRoutes } from "./mcp/server.js";

export const app = new Hono();

app.use("*", logger());
app.use("*", cors({ origin: "http://localhost:5173" }));

app.route("/api/documents", documentRoutes);
app.route("/api/ontologies", ontologyRoutes);
app.route("/api/conversations", conversationRoutes);
app.route("/api/collibra", collibraRoutes);
app.route("/api/confluence", confluenceRoutes);
app.route("/api/projects", projectRoutes);
app.route("/api/source-jobs", sourceJobRoutes);
app.route("/api/projects", factRoutes);
if (process.env.WARNINGS_FF === "true") {
  app.route("/api/projects", warningRoutes);
}
app.route("/api/skills", skillRoutes);
app.route("/api/settings", settingsRoutes);
app.route("/marketplace", marketplaceRoutes);
app.route("/mcp", mcpRoutes);

app.get("/api/health", (c) => c.json({ status: "ok" }));

app.onError((err, c) => {
  console.error("[error]", err);
  return c.json({ error: "Internal server error" }, 500);
});
