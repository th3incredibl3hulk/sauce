import { drizzle } from "drizzle-orm/postgres-js";
import postgres from "postgres";
import * as schema from "./schema.js";

const connectionString =
  process.env.DATABASE_URL || "postgresql://onto:onto@localhost:5432/ontology_builder";

const client = postgres(connectionString);
export const db = drizzle(client, { schema });
