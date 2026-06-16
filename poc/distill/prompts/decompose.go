package prompts

const DecomposeSystem = `You decompose user questions into 2-4 short knowledge graph search queries. Each query should target ONE concept from the question. Output ONLY a JSON array of strings, nothing else. Example: ["revenue loss projection", "warranty claim risk"]`
